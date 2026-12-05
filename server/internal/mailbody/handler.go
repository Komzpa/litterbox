package mailbody

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	stdhtml "html"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/html"

	"github.com/Komzpa/litterbox/server/internal/bodyversion"
	"github.com/Komzpa/litterbox/server/internal/mailhtml"
	"github.com/Komzpa/litterbox/server/internal/mailhtml/trackers"
	"github.com/Komzpa/litterbox/server/internal/mailvisibility"
	"github.com/Komzpa/litterbox/server/internal/sources/agents"
)

type threadMessage struct {
	ContentMetadata
	ID             string `json:"id"`
	GmailMessageID string `json:"gmail_message_id"`
	SenderName     string `json:"sender_name"`
	SenderAddress  string `json:"sender_address"`
	ReceivedAt     string `json:"received_at"`
	HTML           string `json:"html"`
	Unread         bool   `json:"unread"`
	Preview        string `json:"preview"`
}

type Handler struct {
	DB     *sql.DB
	Images *mailhtml.ImageFetcher
}

func (h Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	tenantID, ok := agents.TenantFrom(r.Context())
	if !ok || tenantID == "" {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	cardID := r.PathValue("id")
	if cardID == "" {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	tx, err := h.DB.BeginTx(r.Context(), &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
	if err != nil {
		http.Error(w, "internal server error", 500)
		return
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(r.Context(), `SELECT set_config('litterbox.tenant_id',$1,true)`, tenantID); err != nil {
		http.Error(w, "internal server error", 500)
		return
	}
	var source string
	var account, threadID, address sql.NullString
	var raw, version string
	err = tx.QueryRowContext(r.Context(), `SELECT c.source,c.account_id::text,c.gmail_thread_id,a.address,b.html,`+bodyversion.SQL+` FROM cards c JOIN card_bodies b ON b.tenant_id=c.tenant_id AND b.card_id=c.id LEFT JOIN accounts a ON a.tenant_id=c.tenant_id AND a.id=c.account_id WHERE c.tenant_id=$1 AND c.id=$2`, tenantID, cardID).Scan(&source, &account, &threadID, &address, &raw, &version)
	if errors.Is(err, sql.ErrNoRows) {
		http.NotFound(w, r)
		return
	}
	if err != nil {
		http.Error(w, "internal server error", 500)
		return
	}
	messages := []threadMessage{}
	var plainOnly []bool
	if source == "mail" {
		rows, queryErr := tx.QueryContext(r.Context(), `SELECT id::text,gmail_message_id,sender_name,sender_address,received_at,html,text,('UNREAD' = ANY(labels)) FROM messages WHERE tenant_id=$1 AND card_id=$2 AND `+mailvisibility.SQL+` ORDER BY received_at ASC,gmail_message_id ASC`, tenantID, cardID)
		if queryErr != nil {
			http.Error(w, "internal server error", 500)
			return
		}
		for rows.Next() {
			var message threadMessage
			var received time.Time
			var plain string
			if queryErr = rows.Scan(&message.ID, &message.GmailMessageID, &message.SenderName, &message.SenderAddress, &received, &message.HTML, &plain, &message.Unread); queryErr != nil {
				rows.Close()
				http.Error(w, "internal server error", 500)
				return
			}
			message.Preview = messagePreview(plain, message.HTML)
			isPlain := message.HTML == "" && plain != ""
			if isPlain {
				message.HTML = "<pre>" + stdhtml.EscapeString(plain) + "</pre>"
			}
			message.ReceivedAt = received.UTC().Format(time.RFC3339Nano)
			messages = append(messages, message)
			plainOnly = append(plainOnly, isPlain)
		}
		queryErr = rows.Err()
		rows.Close()
		if queryErr != nil {
			http.Error(w, "internal server error", 500)
			return
		}
		for i := range messages {
			messages[i].ContentMetadata, err = MessageContent(r.Context(), tx, tenantID, cardID, messages[i].ID)
			if err != nil {
				http.Error(w, "internal server error", 500)
				return
			}
		}
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, "internal server error", 500)
		return
	}
	if source == "mail" {
		for i := range messages {
			if messages[i].HTML != "" && !plainOnly[i] {
				messages[i].HTML, err = Sanitize(r.Context(), messages[i].HTML, h.Images)
				if err != nil {
					http.Error(w, "internal server error", 500)
					return
				}
			}
			if messages[i].HTML == "" && len(messages[i].Invitations) == 0 {
				messages[i].HTML = "<p>Unsupported/empty message — open in Gmail</p>"
			}
		}
	}
	// Mail bodies keep the Sanitize pipeline and the account-aware Gmail URL.
	// Any other source is a server-built document: serve it exactly as stored,
	// with no account, thread or external destination.
	var clean string
	if source == "mail" {
		clean, err = Sanitize(r.Context(), raw, h.Images)
		if err != nil {
			http.Error(w, "internal server error", 500)
			return
		}
	} else {
		clean = raw
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "private, no-store")
	if err := json.NewEncoder(w).Encode(struct {
		HTML         string          `json:"html"`
		ThreadID     string          `json:"threadId"`
		AccountID    string          `json:"accountId"`
		SourceURL    string          `json:"source_url,omitempty"`
		Messages     []threadMessage `json:"messages"`
		ShapeVersion int             `json:"shape_version"`
		BodyVersion  string          `json:"body_version"`
	}{clean, threadID.String, account.String, gmailSourceURL(address.String, threadID.String), messages, 2, version}); err != nil {
		return
	}
}

func messagePreview(plain, source string) string {
	if strings.TrimSpace(plain) == "" {
		root, err := html.Parse(strings.NewReader(source))
		if err == nil {
			var b strings.Builder
			var walk func(*html.Node)
			walk = func(n *html.Node) {
				if n.Type == html.ElementNode && (n.Data == "style" || n.Data == "script" || n.Data == "head") {
					return
				}
				if n.Type == html.TextNode {
					b.WriteString(n.Data)
					b.WriteByte(' ')
				}
				for c := n.FirstChild; c != nil; c = c.NextSibling {
					walk(c)
				}
			}
			walk(root)
			plain = b.String()
		}
	}
	runes := []rune(strings.Join(strings.Fields(plain), " "))
	if len(runes) > 120 {
		runes = runes[:120]
	}
	return string(runes)
}

// gmailSourceURL builds the account-aware Gmail thread permalink from the
// authoritative stored account address and Gmail thread id. It returns ""
// when either input is missing instead of fabricating a destination.
func gmailSourceURL(address, threadID string) string {
	if address == "" || threadID == "" {
		return ""
	}
	return "https://mail.google.com/mail/?authuser=" + url.QueryEscape(address) + "#all/" + url.PathEscape(threadID)
}

type fetchedImage struct {
	img mailhtml.Image
	err error
}

func collectImageURLs(root *html.Node) []string {
	var urls []string
	seen := map[string]struct{}{}
	var collect func(*html.Node)
	collect = func(n *html.Node) {
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			if c.Type == html.ElementNode && (c.Data == "script" || c.Data == "iframe" || c.Data == "object" || c.Data == "embed" || c.Data == "form") {
				continue
			}
			if c.Type == html.ElementNode && attr(c, "data-image-placeholder") == "true" {
				continue
			}
			if c.Type == html.ElementNode && c.Data == "img" {
				src := attr(c, "src")
				if original := attr(c, "data-original-src"); original != "" {
					src = original
				}
				if !tracker(src, c.Attr) {
					low := strings.ToLower(src)
					alreadyCached := strings.HasPrefix(attr(c, "src"), "data:image/") && attr(c, "data-fetch-state") == "available"
					if (strings.HasPrefix(low, "http://") || strings.HasPrefix(low, "https://")) && !alreadyCached {
						if _, ok := seen[src]; !ok {
							seen[src] = struct{}{}
							urls = append(urls, src)
						}
					}
				}
			}
			collect(c)
		}
	}
	collect(root)
	return urls
}

func fetchUniqueImages(ctx context.Context, urls []string, fetcher *mailhtml.ImageFetcher) map[string]fetchedImage {
	out := make(map[string]fetchedImage, len(urls))
	if fetcher == nil || len(urls) == 0 {
		return out
	}
	results := make([]fetchedImage, len(urls))
	jobs := make(chan int, len(urls))
	for i := range urls {
		jobs <- i
	}
	close(jobs)
	workers := 4
	if len(urls) < workers {
		workers = len(urls)
	}
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			for i := range jobs {
				img, err := fetcher.FetchImage(ctx, urls[i])
				results[i] = fetchedImage{img: img, err: err}
			}
		}()
	}
	wg.Wait()
	for i, u := range urls {
		out[u] = results[i]
	}
	return out
}

func Sanitize(ctx context.Context, source string, fetcher *mailhtml.ImageFetcher) (string, error) {
	root, err := html.Parse(strings.NewReader(source))
	if err != nil {
		return "", err
	}
	var fetchedImages map[string]fetchedImage
	if fetcher != nil {
		fetchedImages = fetchUniqueImages(ctx, collectImageURLs(root), fetcher)
	}
	var walk func(*html.Node)
	walk = func(n *html.Node) {
		for c := n.FirstChild; c != nil; {
			next := c.NextSibling
			if c.Type == html.ElementNode && (c.Data == "script" || c.Data == "iframe" || c.Data == "object" || c.Data == "embed" || c.Data == "form") {
				n.RemoveChild(c)
				c = next
				continue
			}
			if c.Type == html.ElementNode && attr(c, "data-image-placeholder") == "true" {
				n.RemoveChild(c)
				c = next
				continue
			}
			if c.Type == html.ElementNode && c.Data == "img" {
				src := attr(c, "src")
				if original := attr(c, "data-original-src"); original != "" {
					src = original
				}
				if tracker(src, c.Attr) {
					n.RemoveChild(c)
					c = next
					continue
				}
				prepareImage(ctx, c, src, fetcher, fetchedImages)
			}
			if c.Type == html.ElementNode {
				attrs := c.Attr[:0]
				for _, a := range c.Attr {
					key := strings.ToLower(a.Key)
					value := strings.TrimSpace(a.Val)
					if strings.HasPrefix(key, "on") || key == "srcdoc" || key == "formaction" {
						continue
					}
					if key == "href" || key == "src" || key == "xlink:href" {
						low := strings.ToLower(value)
						if strings.HasPrefix(low, "javascript:") || strings.HasPrefix(low, "data:text/html") {
							continue
						}
					}

					a.Val = value
					attrs = append(attrs, a)
				}
				c.Attr = attrs
			}
			walk(c)
			c = next
		}
	}
	walk(root)
	var b strings.Builder
	for c := root.FirstChild; c != nil; c = c.NextSibling {
		if err := html.Render(&b, c); err != nil {
			return "", err
		}
	}
	return b.String(), nil
}
func tracker(src string, attrs []html.Attribute) bool {
	if strings.TrimSpace(src) == "" {
		return true
	}
	// Tracking rules describe network URLs. Inline data:/cid: images are
	// already local; running ~470 case-insensitive patterns over a
	// multi-megabyte data URI pegged the server CPU during content repair.
	if low := strings.ToLower(strings.TrimSpace(src)); strings.HasPrefix(low, "http://") || strings.HasPrefix(low, "https://") || strings.HasPrefix(low, "//") {
		if matched, _ := trackers.IsTracker(src); matched {
			return true
		}
	}
	values := make(map[string]string, len(attrs))
	for _, a := range attrs {
		values[strings.ToLower(a.Key)] = a.Val
	}
	return trackers.IsTinyOrHidden(values)
}

// Image provenance travels with the stored HTML. An unavailable remote image
// has no network-loading src, but retains a visible original link and retry input.
func attr(n *html.Node, key string) string {
	for _, a := range n.Attr {
		if a.Key == key {
			return a.Val
		}
	}
	return ""
}
func setAttr(n *html.Node, key, value string) {
	for i := range n.Attr {
		if n.Attr[i].Key == key {
			n.Attr[i].Val = value
			return
		}
	}
	n.Attr = append(n.Attr, html.Attribute{Key: key, Val: value})
}
func prepareImage(ctx context.Context, n *html.Node, original string, fetcher *mailhtml.ImageFetcher, fetchedImages map[string]fetchedImage) {
	low := strings.ToLower(original)
	if !strings.HasPrefix(low, "http://") && !strings.HasPrefix(low, "https://") {
		return
	}
	setAttr(n, "data-original-src", original)
	// Already cached images never need another request.
	if strings.HasPrefix(attr(n, "src"), "data:image/") && attr(n, "data-fetch-state") == "available" {
		return
	}
	var fetched mailhtml.Image
	err := errors.New("image fetcher is not configured")
	if res, ok := fetchedImages[original]; ok {
		fetched, err = res.img, res.err
	} else if fetcher != nil {
		fetched, err = fetcher.FetchImage(ctx, original)
	}
	if err == nil {
		setAttr(n, "src", "data:"+fetched.ContentType+";base64,"+base64.StdEncoding.EncodeToString(fetched.Bytes))
		setAttr(n, "data-fetch-state", "available")
		return
	}
	attrs := n.Attr[:0]
	for _, a := range n.Attr {
		if a.Key != "src" {
			attrs = append(attrs, a)
		}
	}
	n.Attr = attrs
	setAttr(n, "data-fetch-state", "unavailable")
	if attr(n, "alt") == "" {
		setAttr(n, "alt", "Image unavailable")
	}
	link := &html.Node{Type: html.ElementNode, Data: "a", Attr: []html.Attribute{{Key: "href", Val: original}, {Key: "data-image-placeholder", Val: "true"}}}
	link.AppendChild(&html.Node{Type: html.TextNode, Data: "Image unavailable — open original"})
	n.Parent.InsertBefore(link, n.NextSibling)
}
