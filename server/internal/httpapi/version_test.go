package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/Komzpa/litterbox/server/internal/auth"
)

func TestVersionContractAndBuildHeaders(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/version", Version("abc123", 1))
	response := httptest.NewRecorder()
	BuildHeader("abc123", APIVersion, mux).ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/v1/version", nil))
	if response.Header().Get("X-Litterbox-Build") != "abc123" {
		t.Fatalf("build header = %q", response.Header().Get("X-Litterbox-Build"))
	}
	if response.Header().Get("X-Litterbox-Api") != "1" {
		t.Fatalf("API header = %q", response.Header().Get("X-Litterbox-Api"))
	}
	var body struct {
		API          int    `json:"api"`
		MinClientAPI int    `json:"min_client_api"`
		ServerBuild  string `json:"server_build"`
		ServerID     string `json:"server_id"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.API != 1 || body.MinClientAPI != 1 || body.ServerBuild != "abc123" || body.ServerID != "" {
		t.Fatalf("version body = %#v", body)
	}
}

func TestVersionWithServerIDExposure(t *testing.T) {
	id := ComputeServerID("tenant-1", 1700000000)
	h := VersionWithServerID("abc123", 1, func(context.Context) string { return id })

	cases := []struct {
		name    string
		host    string
		headers map[string]string
		wantID  string
	}{
		{name: "direct-private-ipv4", host: "192.168.10.20:8081", wantID: id},
		{name: "direct-loopback", host: "127.0.0.1:8081", wantID: id},
		{name: "direct-local-mdns", host: "litterbox.local:8081", wantID: id},
		{name: "public-host", host: "example.org:9443", wantID: ""},
		{name: "forwarded-xff", host: "192.168.10.20:8081", headers: map[string]string{"X-Forwarded-For": "1.2.3.4"}, wantID: ""},
		{name: "forwarded-xfp", host: "127.0.0.1:8081", headers: map[string]string{"X-Forwarded-Proto": "https"}, wantID: ""},
		{name: "forwarded-rfc", host: "127.0.0.1:8081", headers: map[string]string{"Forwarded": "for=1.2.3.4"}, wantID: ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "http://"+tc.host+"/v1/version", nil)
			req.Host = tc.host
			for k, v := range tc.headers {
				req.Header.Set(k, v)
			}
			res := httptest.NewRecorder()
			h.ServeHTTP(res, req)
			var body struct {
				ServerID string `json:"server_id"`
			}
			if err := json.Unmarshal(res.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if body.ServerID != tc.wantID {
				t.Fatalf("server_id=%q want=%q", body.ServerID, tc.wantID)
			}
		})
	}
}

func TestAuthMiddlewareSetsServerIDHeaderOnlyWhenAuthenticated(t *testing.T) {
	token := "valid-device-token"
	digest := sha256.Sum256([]byte(token))
	fixture := updateAuthFixture{tokenHash: hex.EncodeToString(digest[:])}
	h := auth.NewHandler(fixture, "")
	h.ServerID = func(context.Context) string { return "server-id-deadbeef" }

	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/cards", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) })
	protected := h.Middleware(mux)

	unauth := httptest.NewRecorder()
	protected.ServeHTTP(unauth, httptest.NewRequest(http.MethodGet, "/v1/cards", nil))
	if unauth.Code != http.StatusUnauthorized || unauth.Header().Get(ServerIDHeader) != "" {
		t.Fatalf("unauth code=%d header=%q", unauth.Code, unauth.Header().Get(ServerIDHeader))
	}

	authedReq := httptest.NewRequest(http.MethodGet, "/v1/cards", nil)
	authedReq.Header.Set("Authorization", "Bearer "+token)
	authed := httptest.NewRecorder()
	protected.ServeHTTP(authed, authedReq)
	if authed.Code != http.StatusOK || authed.Header().Get(ServerIDHeader) != "server-id-deadbeef" {
		t.Fatalf("authed code=%d header=%q", authed.Code, authed.Header().Get(ServerIDHeader))
	}
}
