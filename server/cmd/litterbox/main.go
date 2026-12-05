package main

import (
	"context"
	"database/sql"
	"flag"
	"log"
	"net/http"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/Komzpa/litterbox/server/internal/a2a"
	"github.com/Komzpa/litterbox/server/internal/auth"
	"github.com/Komzpa/litterbox/server/internal/cards"
	"github.com/Komzpa/litterbox/server/internal/diagnostics"
	"github.com/Komzpa/litterbox/server/internal/gmail"
	"github.com/Komzpa/litterbox/server/internal/gmailsync"
	"github.com/Komzpa/litterbox/server/internal/httpapi"
	"github.com/Komzpa/litterbox/server/internal/ingest"
	"github.com/Komzpa/litterbox/server/internal/journal"
	"github.com/Komzpa/litterbox/server/internal/mailbody"
	"github.com/Komzpa/litterbox/server/internal/offline"
	"github.com/Komzpa/litterbox/server/internal/ops"
	"github.com/Komzpa/litterbox/server/internal/reminders"
	"github.com/Komzpa/litterbox/server/internal/senderphoto"
	"github.com/Komzpa/litterbox/server/internal/sources/agents"
	"github.com/jackc/pgx/v5/pgxpool"
	_ "github.com/jackc/pgx/v5/stdlib"
)

var buildSHA = "unknown"
var minClientAPI = httpapi.APIVersion

func main() {
	if len(os.Args) > 1 && os.Args[1] == "ingest-todos" {
		os.Exit(RunIngestTodos(os.Args[2:], os.Stdout))
	}
	if len(os.Args) > 1 && os.Args[1] == "ingest-agents" {
		os.Exit(RunIngestAgents(os.Args[2:], os.Stdout))
	}
	if len(os.Args) > 1 && os.Args[1] == "connect" {
		os.Exit(RunConnect(os.Args[2:], os.Stdout))
	}

	listenAddr := envOrDefault("LISTEN_ADDR", ":8080")
	databaseURL := os.Getenv("DATABASE_URL")
	devTenantID := os.Getenv("LITTERBOX_DEV_TENANT_ID")
	androidAPKPath := os.Getenv("LITTERBOX_ANDROID_APK_PATH")
	androidVersion := os.Getenv("LITTERBOX_ANDROID_VERSION")
	androidPackage := os.Getenv("LITTERBOX_ANDROID_PACKAGE")
	timezone := time.Local.String()
	noteSink := os.Getenv("LITTERBOX_NOTE_SINK")
	flag.StringVar(&listenAddr, "listen", listenAddr, "HTTP listen address (or LISTEN_ADDR)")
	flag.StringVar(&databaseURL, "database-url", databaseURL, "PostgreSQL connection URL (or DATABASE_URL)")
	flag.StringVar(&devTenantID, "dev-tenant-id", devTenantID, "development-only tenant UUID for cards API (or LITTERBOX_DEV_TENANT_ID)")
	flag.StringVar(&timezone, "tz", timezone, "timezone for card display (default system local)")
	flag.StringVar(&noteSink, "note-sink", noteSink, "Markdown daily-note path receiving generator feedback")
	flag.IntVar(&minClientAPI, "min-client-api", minClientAPI, "minimum supported client API version")
	flag.Parse()

	mux := http.NewServeMux()
	httpapi.RegisterPublicPages(mux)
	mux.HandleFunc("GET /healthz", httpapi.Healthz)
	var serverIDFn func(context.Context) string
	mux.HandleFunc("GET /v1/version", httpapi.VersionWithServerID(buildSHA, minClientAPI, func(ctx context.Context) string {
		if serverIDFn == nil {
			return ""
		}
		return serverIDFn(ctx)
	}))
	var protected http.Handler = mux
	var ingestHandler *ingest.Handler
	if databaseURL != "" {
		// HTTP auth requests run concurrently; each lookup/transaction needs its own connection.
		pg, err := pgxpool.New(context.Background(), databaseURL)
		if err != nil {
			log.Fatal(err)
		}
		defer pg.Close()
		var serverIDMu sync.Mutex
		var cachedServerID string
		serverIDFn = func(ctx context.Context) string {
			serverIDMu.Lock()
			if cachedServerID != "" {
				id := cachedServerID
				serverIDMu.Unlock()
				return id
			}
			serverIDMu.Unlock()
			var tenantID string
			if err := pg.QueryRow(ctx, "SELECT id::text FROM litterbox_worker_tenants() LIMIT 1").Scan(&tenantID); err != nil || tenantID == "" {
				return ""
			}
			tx, err := pg.Begin(ctx)
			if err != nil {
				return ""
			}
			defer tx.Rollback(ctx)
			if _, err := tx.Exec(ctx, "SELECT set_config('litterbox.tenant_id', $1, true)", tenantID); err != nil {
				return ""
			}
			var epoch int64
			if err := tx.QueryRow(ctx, "SELECT EXTRACT(EPOCH FROM created_at)::bigint FROM tenants WHERE id = $1::uuid", tenantID).Scan(&epoch); err != nil {
				return ""
			}
			_ = tx.Commit(ctx)
			id := httpapi.ComputeServerID(tenantID, epoch)
			serverIDMu.Lock()
			cachedServerID = id
			serverIDMu.Unlock()
			return id
		}
		authHandler := auth.NewHandler(auth.NewPostgresStore(pg), devTenantID)
		authHandler.ServerID = serverIDFn
		authHandler.Register(mux)
		protected = authHandler.Middleware(mux)
		diagnostics.Register(mux, diagnostics.PostgresStore{DB: pg})
		androidManifest, androidDownload := httpapi.AndroidUpdateHandlers(androidAPKPath, androidVersion, androidPackage)
		mux.Handle("GET "+httpapi.AndroidUpdateManifestPath, androidManifest)
		mux.Handle("GET "+httpapi.AndroidUpdateAPKPath, androidDownload)
		db, err := sql.Open("pgx", databaseURL)
		if err != nil {
			log.Fatal(err)
		}
		if err := db.Ping(); err != nil {
			log.Fatal(err)
		}
		wakerPool, err := pgxpool.New(context.Background(), databaseURL)
		if err != nil {
			log.Fatal(err)
		}
		defer wakerPool.Close()
		wakerCtx, stopWaker := context.WithCancel(context.Background())
		defer stopWaker()
		ops.StartWaker(wakerCtx, wakerPool)
		defer db.Close()
		pool, poolErr := pgxpool.New(context.Background(), databaseURL)
		if poolErr != nil {
			log.Fatal(poolErr)
		}
		defer pool.Close()
		journalPool, err := pgxpool.New(context.Background(), databaseURL)
		if err != nil {
			log.Fatal(err)
		}
		defer journalPool.Close()
		journalStore := journal.Store{DB: journalPool, Cards: journal.SQLCardIngest{DB: journalPool}}
		journalStore.Register(mux)
		journalMux := http.NewServeMux()
		journalStore.RegisterPrivate(journalMux)
		mux.Handle("/v1/journal", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			if tenant, ok := cards.TenantFrom(r.Context()); ok {
				ctx = journal.WithTenant(ctx, tenant)
			}
			journalMux.ServeHTTP(w, r.WithContext(ctx))
		}))
		mux.Handle("/v1/journal/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			if tenant, ok := cards.TenantFrom(r.Context()); ok {
				ctx = journal.WithTenant(ctx, tenant)
			}
			journalMux.ServeHTTP(w, r.WithContext(ctx))
		}))
		mux.Handle("/v1/mcp-tokens", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			if tenant, ok := cards.TenantFrom(r.Context()); ok {
				ctx = journal.WithTenant(ctx, tenant)
			}
			journalMux.ServeHTTP(w, r.WithContext(ctx))
		}))
		mux.Handle("/v1/mcp-tokens/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			if tenant, ok := cards.TenantFrom(r.Context()); ok {
				ctx = journal.WithTenant(ctx, tenant)
			}
			journalMux.ServeHTTP(w, r.WithContext(ctx))
		}))
		ingestHandler = &ingest.Handler{DB: db, Pool: pool}
		mux.Handle("POST /v1/ingest", ingestHandler)
		go func() {
			if err := ingest.RunCallbacks(context.Background(), db, &http.Client{Timeout: 10 * time.Second}); err != nil {
				log.Printf("source callback worker stopped: %v", err)
			}
		}()
		devOnly := func(next http.Handler) http.Handler {
			return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				tenant, ok := cards.TenantFrom(r.Context())
				if !ok {
					http.Error(w, "unauthorized", http.StatusUnauthorized)
					return
				}
				ctx := agents.WithTenant(r.Context(), tenant)
				ctx = gmail.WithTenant(ctx, tenant)
				next.ServeHTTP(w, r.WithContext(ctx))
			})
		}
		go func() {
			if err := reminders.Run(context.Background(), db, time.Minute); err != nil {
				log.Printf("reminder scheduler: %v", err)
			}
		}()
		reminderMux := http.NewServeMux()
		(&reminders.Handler{DB: db}).Routes(reminderMux)
		mux.Handle("/v1/reminders", devOnly(reminderMux))
		cardHandler, err := cards.NewHandler(db, timezone, noteSink)
		if err != nil {
			log.Fatal(err)
		}
		eventsCtx, stopEvents := context.WithCancel(context.Background())
		defer stopEvents()
		cardHandler.Events = cards.StartEvents(eventsCtx, databaseURL)
		a2aStore := &a2a.Store{DB: db}
		a2aHandler := &a2a.Handler{Store: a2aStore, Events: a2a.StartEvents(eventsCtx, databaseURL, a2aStore)}
		a2aHandler.Routes(mux)
		bridgeHandler := a2a.NewBridgeHandler(pool)
		mux.Handle("/v1/a2a/ingest", bridgeHandler)
		mux.Handle("/v1/a2a/outbox", bridgeHandler)
		mux.Handle("/v1/a2a/outbox/", bridgeHandler)
		cardMux := http.NewServeMux()
		cardHandler.Routes(cardMux)
		mux.Handle("/v1/cards", devOnly(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { cardMux.ServeHTTP(w, r) })))
		mux.Handle("GET /v1/cards/{id}/body", devOnly(mailbody.Handler{DB: db}))
		mux.Handle("GET /v1/cards/{id}/mail-files/{fileID}", devOnly(http.HandlerFunc(mailbody.Handler{DB: db}.DownloadFile)))
		// R67: authenticated card-scoped Google sender photo (server-mediated
		// bytes; no provider URLs, tokens, or addresses in URLs/logs).
		mux.Handle("GET /v1/cards/{id}/sender-photo", devOnly(senderphoto.Handler{DB: db}))
		mux.Handle("/v1/cards/", devOnly(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { cardMux.ServeHTTP(w, r) })))
		mux.Handle("GET /v1/gmail/sender-photos/status", devOnly(senderphoto.StatusHandler{DB: db}))
		snapshotAPI := offline.API{DB: db, Identity: func(r *http.Request) (string, bool) { return cards.TenantFrom(r.Context()) }}
		mux.Handle("GET /v1/snapshot", devOnly(http.HandlerFunc(snapshotAPI.Snapshot)))
		mux.Handle("GET /v1/changes", devOnly(http.HandlerFunc(snapshotAPI.Changes)))
		opsAPI := ops.API{DB: pool, Identity: func(ctx context.Context) (string, string, bool) {
			device, ok := auth.DeviceFromContext(ctx)
			if device.DeviceID == "development" {
				return device.TenantID, "", ok
			}
			return device.TenantID, device.DeviceID, ok
		}}
		mux.Handle("POST /v1/ops", devOnly(opsAPI))
		if path := os.Getenv("GMAIL_OAUTH_CREDENTIALS"); path != "" {
			credentials, err := gmail.LoadCredentials(path)
			if err != nil {
				log.Fatal(err)
			}
			secret := []byte(os.Getenv("GMAIL_OAUTH_STATE_SECRET"))
			if len(secret) < 32 {
				log.Fatal("GMAIL_OAUTH_STATE_SECRET must be at least 32 bytes")
			}
			callback := os.Getenv("GMAIL_OAUTH_CALLBACK_URL")
			if callback == "" {
				log.Fatal("GMAIL_OAUTH_CALLBACK_URL required")
			}
			web := &gmail.WebHandler{DB: db, Config: gmail.WebConfig{Credentials: credentials, CallbackURL: callback, StateSecret: secret}}
			gmux := http.NewServeMux()
			web.Routes(gmux)
			syncDB, err := pgxpool.New(context.Background(), databaseURL)
			if err != nil {
				log.Fatal(err)
			}
			defer syncDB.Close()
			syncCtx, stopSync := context.WithCancel(context.Background())
			defer stopSync()
			syncer := &gmailsync.Syncer{DB: syncDB, Build: buildSHA, Client: gmailsync.ClientFactory(credentials.ClientID, credentials.ClientSecret, "", "", nil)}
			gmailsync.RegisterOps(gmailsync.ClientForCard(credentials.ClientID, credentials.ClientSecret, "", "", nil))
			mux.Handle("POST /v1/gmail/sync", devOnly(gmailsync.TriggerHandler{
				Context:  syncCtx,
				Identity: func(r *http.Request) (string, bool) { return cards.TenantFrom(r.Context()) },
				Accounts: func(ctx context.Context) ([]gmailsync.Account, error) { return gmailsync.LoadAccounts(ctx, syncDB) },
				Trigger:  syncer.Trigger,
			}))
			go func() {
				for syncCtx.Err() == nil {
					if err := syncer.Run(syncCtx, func(ctx context.Context) ([]gmailsync.Account, error) { return gmailsync.LoadAccounts(ctx, syncDB) }); err != nil && syncCtx.Err() == nil {
						log.Printf("Gmail synchronization: build=%s %v", buildSHA, err)
					}
					select {
					case <-syncCtx.Done():
						return
					case <-time.After(time.Minute):
					}
				}
			}()
			for _, route := range []string{gmail.AccountsPath, gmail.AccountsPath + "/", gmail.ConnectPath, gmail.PhotoConsentPath} {
				mux.Handle(route, devOnly(gmux))
			}
			mux.Handle(gmail.OAuthCallbackPath, gmux)
		}
	}
	server := &http.Server{Addr: listenAddr, Handler: httpapi.BuildHeader(buildSHA, httpapi.APIVersion, protected)}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	serveErr := make(chan error, 1)
	go func() {
		log.Printf("HTTP server listening on %s", listenAddr)
		serveErr <- server.ListenAndServe()
	}()

	select {
	case err := <-serveErr:
		if err != nil && err != http.ErrServerClosed {
			log.Fatal(err)
		}
	case <-ctx.Done():
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdownCtx); err != nil {
			log.Printf("graceful shutdown failed: %v", err)
			if closeErr := server.Close(); closeErr != nil {
				log.Printf("server close failed: %v", closeErr)
			}
		}
		if err := <-serveErr; err != nil && err != http.ErrServerClosed {
			log.Printf("HTTP server failed: %v", err)
		}
	}
	if ingestHandler != nil {
		clusterCtx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		if err := ingestHandler.Shutdown(clusterCtx); err != nil {
			log.Printf("ingest clustering shutdown: %v; reruns on next ingest or sync", err)
		}
	}
}

func envOrDefault(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}
