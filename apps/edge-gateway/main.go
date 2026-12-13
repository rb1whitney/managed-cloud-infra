package main

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"
)

const maxBodyBytes = 1 << 20

type config struct {
	Port            string
	CloudBootURL    string
	AuditServiceURL string
	EdgeAPIKey      string
}

func loadConfig() config {
	return config{
		Port:            envOrDefault("PORT", "8080"),
		CloudBootURL:    envOrDefault("CLOUD_BOOT_URL", "http://cloud-boot-app.cloud-boot-app.svc.cluster.local:8090/cloud-boot-app/actuator/health"),
		AuditServiceURL: envOrDefault("AUDIT_SERVICE_URL", "http://audit-service.cloud-boot-app.svc.cluster.local:8000/events"),
		EdgeAPIKey:      os.Getenv("EDGE_API_KEY"),
	}
}

func envOrDefault(k, fallback string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return fallback
}

// Headers Envoy needs on outbound calls to join them to the inbound request's trace
var traceHeaders = []string{"traceparent", "tracestate", "x-request-id", "b3", "x-b3-traceid", "x-b3-spanid", "x-b3-parentspanid", "x-b3-sampled", "x-b3-flags"}

func copyTraceHeaders(dst, src http.Header) {
	for _, h := range traceHeaders {
		if v := src.Get(h); v != "" {
			dst.Set(h, v)
		}
	}
}

func extractAPIKey(r *http.Request) string {
	if k := r.Header.Get("X-API-Key"); k != "" {
		return k
	}
	if auth := r.Header.Get("Authorization"); strings.HasPrefix(auth, "Bearer ") {
		return strings.TrimPrefix(auth, "Bearer ")
	}
	return ""
}

func requireAuth(expected string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if expected == "" {
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "authentication not configured"})
			return
		}
		provided := extractAPIKey(r)
		if len(provided) == 0 || subtle.ConstantTimeCompare([]byte(provided), []byte(expected)) != 1 {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
			return
		}
		next(w, r)
	}
}

func newServer(cfg config) http.Handler {
	client := &http.Client{
		Timeout: 3 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	mux := http.NewServeMux()

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok", "service": "edge-gateway"})
	})
	mux.HandleFunc("/readyz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ready", "service": "edge-gateway"})
	})
	mux.HandleFunc("/metrics", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4")
		_, _ = w.Write([]byte("# HELP edge_gateway_up Service up gauge\n# TYPE edge_gateway_up gauge\nedge_gateway_up 1\n"))
	})

	mux.HandleFunc("/api/overview", requireAuth(cfg.EdgeAPIKey, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var (
			cbStatus    any
			auditStatus any
			cbOK        bool
			auditOK     bool
			wg          sync.WaitGroup
		)
		wg.Add(2)
		go func() {
			defer wg.Done()
			cbStatus, cbOK = fetchJSON(r.Context(), client, cfg.CloudBootURL, r.Header)
		}()
		go func() {
			defer wg.Done()
			auditStatus, auditOK = fetchJSON(r.Context(), client, cfg.AuditServiceURL, r.Header)
		}()
		wg.Wait()
		code := http.StatusOK
		if !cbOK || !auditOK {
			code = http.StatusBadGateway
		}
		writeJSON(w, code, map[string]any{
			"service":       "edge-gateway",
			"cloud_boot":    cbStatus,
			"audit_service": auditStatus,
		})
	}))

	mux.HandleFunc("/api/events", requireAuth(cfg.EdgeAPIKey, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
		body, err := io.ReadAll(r.Body)
		if err != nil {
			if strings.Contains(err.Error(), "request body too large") {
				http.Error(w, "payload too large", http.StatusRequestEntityTooLarge)
				return
			}
			http.Error(w, "invalid body", http.StatusBadRequest)
			return
		}
		req, err := http.NewRequestWithContext(r.Context(), http.MethodPost, cfg.AuditServiceURL, bytes.NewReader(body))
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
			return
		}
		req.Header.Set("Content-Type", "application/json")
		copyTraceHeaders(req.Header, r.Header)
		resp, err := client.Do(req)
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
			return
		}
		defer resp.Body.Close()
		respBytes, _ := io.ReadAll(io.LimitReader(resp.Body, maxBodyBytes))
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(resp.StatusCode)
		_, _ = w.Write(respBytes)
	}))

	return mux
}

func fetchJSON(ctx context.Context, client *http.Client, url string, inbound http.Header) (any, bool) {
	if url == "" {
		return map[string]string{"status": "unconfigured"}, false
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return map[string]string{"status": "error", "detail": err.Error()}, false
	}
	copyTraceHeaders(req.Header, inbound)
	resp, err := client.Do(req)
	if err != nil {
		return map[string]string{"status": "error", "detail": err.Error()}, false
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return map[string]string{"status": "error", "detail": err.Error()}, false
	}
	healthy := resp.StatusCode >= 200 && resp.StatusCode < 300
	var parsed any
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return map[string]any{"status_code": resp.StatusCode, "raw": string(raw)}, healthy
	}
	return parsed, healthy
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func main() {
	cfg := loadConfig()
	srv := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           newServer(cfg),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	go func() {
		log.Printf("edge-gateway listening on :%s", cfg.Port)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()

	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdownCtx)
}
