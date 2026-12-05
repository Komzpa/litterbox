package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"strings"
)

const APIVersion = 1
const ServerIDHeader = "X-Litterbox-Server-Id"

// ComputeServerID derives a stable cryptographic identity for a server's
// database tenant so clients can verify a local LAN endpoint unauthenticated
// before sending a Bearer token.
func ComputeServerID(tenantID string, createdAtUnix int64) string {
	sum := sha256.Sum256([]byte("litterbox-server-id:" + tenantID + ":" + strconv.FormatInt(createdAtUnix, 10)))
	return hex.EncodeToString(sum[:])
}

// IsDirectLocalRequest returns true only when the request arrived directly
// over a loopback/private/local address without reverse-proxy forwarding headers.
func IsDirectLocalRequest(r *http.Request) bool {
	for _, h := range []string{"X-Forwarded-For", "X-Forwarded-Proto", "X-Forwarded-Host", "X-Real-Ip", "Forwarded"} {
		if strings.TrimSpace(r.Header.Get(h)) != "" {
			return false
		}
	}
	host := strings.TrimSpace(r.Host)
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.Trim(host, "[]")
	if host == "" {
		return false
	}
	lower := strings.ToLower(host)
	if lower == "localhost" || strings.HasSuffix(lower, ".local") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && (ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast())
}

func Version(serverBuild string, minClientAPI int) http.HandlerFunc {
	return VersionWithServerID(serverBuild, minClientAPI, nil)
}

func VersionWithServerID(serverBuild string, minClientAPI int, serverID func(context.Context) string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var id string
		if serverID != nil && IsDirectLocalRequest(r) {
			id = serverID(r.Context())
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(struct {
			API          int    `json:"api"`
			MinClientAPI int    `json:"min_client_api"`
			ServerBuild  string `json:"server_build"`
			ServerID     string `json:"server_id,omitempty"`
		}{APIVersion, minClientAPI, serverBuild, id})
	}
}

func BuildHeader(build string, api int, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Litterbox-Build", build)
		w.Header().Set("X-Litterbox-Api", fmt.Sprint(api))
		next.ServeHTTP(w, r)
	})
}
