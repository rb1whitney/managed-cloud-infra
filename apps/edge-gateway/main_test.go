package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

func TestHealthAndReady(t *testing.T) {
	srv := newServer(config{Port: "8080"})
	for _, path := range []string{"/healthz", "/readyz"} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		w := httptest.NewRecorder()
		srv.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("%s expected 200, got %d", path, w.Code)
		}
	}
}

func TestOverviewAggregatesDownstreamAndSecretStatus(t *testing.T) {
	cloudBootMock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"status":"UP"}`))
	}))
	defer cloudBootMock.Close()

	auditMock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"count":2,"events":[]}`))
	}))
	defer auditMock.Close()

	srv := newServer(config{
		Port:            "8080",
		CloudBootURL:    cloudBootMock.URL,
		AuditServiceURL: auditMock.URL,
		EdgeAPIKey:      "test-secret-value",
	})

	req := httptest.NewRequest(http.MethodGet, "/api/overview", nil)
	req.Header.Set("X-API-Key", "test-secret-value")
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}

	var body map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("invalid json: %v", err)
	}
	if _, exists := body["secret_loaded"]; exists {
		t.Fatalf("secret_loaded must not be exposed in overview response")
	}
	if strings.Contains(w.Body.String(), "test-secret-value") {
		t.Fatalf("secret value must never be leaked in response")
	}
}

func TestPostEventForwardsToAudit(t *testing.T) {
	var receivedMethod string
	auditMock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		receivedMethod = r.Method
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"status":"recorded"}`))
	}))
	defer auditMock.Close()

	srv := newServer(config{
		Port:            "8080",
		AuditServiceURL: auditMock.URL,
		EdgeAPIKey:      "test-secret-value",
	})

	req := httptest.NewRequest(http.MethodPost, "/api/events", strings.NewReader(`{"action":"login"}`))
	req.Header.Set("Authorization", "Bearer test-secret-value")
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)

	if w.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d", w.Code)
	}
	if receivedMethod != http.MethodPost {
		t.Fatalf("expected POST forwarded, got %s", receivedMethod)
	}
}

func TestMetricsEndpoint(t *testing.T) {
	srv := newServer(config{Port: "8080"})
	req := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", w.Code)
	}
	if !strings.Contains(w.Body.String(), "edge_gateway_up 1") {
		t.Fatalf("expected prometheus metric edge_gateway_up, got %s", w.Body.String())
	}
}

func TestOverviewReturns502WhenDownstreamFails(t *testing.T) {
	srv := newServer(config{
		Port:            "8080",
		CloudBootURL:    "http://127.0.0.1:1/unreachable",
		AuditServiceURL: "http://127.0.0.1:1/unreachable",
		EdgeAPIKey:      "test-secret-value",
	})
	req := httptest.NewRequest(http.MethodGet, "/api/overview", nil)
	req.Header.Set("X-API-Key", "test-secret-value")
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)

	if w.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 on downstream failure, got %d", w.Code)
	}
}

func TestOverviewFailsWhenUpstreamRejectsCredentials(t *testing.T) {
	rejecting := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer rejecting.Close()
	healthy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"status":"UP"}`))
	}))
	defer healthy.Close()

	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/overview", nil)
	req.Header.Set("X-API-Key", "test-secret-value")
	newServer(config{CloudBootURL: rejecting.URL, AuditServiceURL: healthy.URL, EdgeAPIKey: "test-secret-value"}).
		ServeHTTP(rec, req)

	if rec.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 when an upstream answers 401, got %d", rec.Code)
	}
}

func TestForwardsTraceHeadersDownstream(t *testing.T) {
	const parent = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
	var mu sync.Mutex
	seen := map[string]string{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		seen[r.Method+" "+r.URL.Path] = r.Header.Get("traceparent") + "|" + r.Header.Get("x-request-id") + "|" + r.Header.Get("Authorization")
		mu.Unlock()
		_, _ = w.Write([]byte(`{"status":"UP"}`))
	}))
	defer upstream.Close()
	srv := newServer(config{CloudBootURL: upstream.URL + "/health", AuditServiceURL: upstream.URL + "/events", EdgeAPIKey: "test-secret-value"})

	for _, req := range []*http.Request{
		httptest.NewRequest(http.MethodGet, "/api/overview", nil),
		httptest.NewRequest(http.MethodPost, "/api/events", strings.NewReader(`{}`)),
	} {
		req.Header.Set("X-API-Key", "test-secret-value")
		req.Header.Set("traceparent", parent)
		req.Header.Set("x-request-id", "req-1")
		req.Header.Set("Authorization", "Bearer do-not-forward")
		srv.ServeHTTP(httptest.NewRecorder(), req)
	}

	for _, call := range []string{"GET /health", "GET /events", "POST /events"} {
		if got := seen[call]; got != parent+"|req-1|" {
			t.Errorf("%s: got %q", call, got)
		}
	}
}

func TestAuthRejectsMissingAndInvalidKey(t *testing.T) {
	srv := newServer(config{EdgeAPIKey: "expected-key"})
	for _, tc := range []struct {
		method string
		path   string
		header string
		value  string
	}{
		{http.MethodGet, "/api/overview", "", ""},
		{http.MethodGet, "/api/overview", "X-API-Key", "wrong-key"},
		{http.MethodGet, "/api/overview", "Authorization", "Bearer wrong-key"},
		{http.MethodPost, "/api/events", "", ""},
		{http.MethodPost, "/api/events", "X-API-Key", "wrong-key"},
	} {
		req := httptest.NewRequest(tc.method, tc.path, strings.NewReader(`{}`))
		if tc.header != "" {
			req.Header.Set(tc.header, tc.value)
		}
		w := httptest.NewRecorder()
		srv.ServeHTTP(w, req)
		if w.Code != http.StatusUnauthorized {
			t.Errorf("%s %s (%s=%s): expected 401, got %d", tc.method, tc.path, tc.header, tc.value, w.Code)
		}
	}
}

func TestAuthFailsClosedWhenKeyUnconfigured(t *testing.T) {
	srv := newServer(config{})
	for _, req := range []*http.Request{
		httptest.NewRequest(http.MethodGet, "/api/overview", nil),
		httptest.NewRequest(http.MethodPost, "/api/events", strings.NewReader(`{}`)),
	} {
		req.Header.Set("X-API-Key", "any")
		w := httptest.NewRecorder()
		srv.ServeHTTP(w, req)
		if w.Code != http.StatusServiceUnavailable {
			t.Errorf("%s %s: expected 503 when EdgeAPIKey empty, got %d", req.Method, req.URL.Path, w.Code)
		}
	}
}

func TestPostEventRejectsOversizedBody(t *testing.T) {
	srv := newServer(config{AuditServiceURL: "http://127.0.0.1:1/events", EdgeAPIKey: "k"})
	oversized := strings.Repeat("a", maxBodyBytes+1)
	req := httptest.NewRequest(http.MethodPost, "/api/events", strings.NewReader(oversized))
	req.Header.Set("X-API-Key", "k")
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)
	if w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("expected 413 for oversized body, got %d", w.Code)
	}
}

func TestClientDoesNotFollowRedirects(t *testing.T) {
	targetCalled := false
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		targetCalled = true
		_, _ = w.Write([]byte(`{"status":"UP"}`))
	}))
	defer target.Close()

	redirector := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusFound)
	}))
	defer redirector.Close()

	srv := newServer(config{CloudBootURL: redirector.URL, AuditServiceURL: redirector.URL, EdgeAPIKey: "k"})
	req := httptest.NewRequest(http.MethodGet, "/api/overview", nil)
	req.Header.Set("X-API-Key", "k")
	w := httptest.NewRecorder()
	srv.ServeHTTP(w, req)
	if targetCalled {
		t.Fatal("edge-gateway must not follow HTTP redirects")
	}
	if w.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 when upstream redirects, got %d", w.Code)
	}
}
