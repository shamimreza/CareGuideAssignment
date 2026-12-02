package server

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"devops-task/internal/config"
	"devops-task/internal/metrics"
)

func newTestServer(t *testing.T) (*Server, *bytes.Buffer) {
	t.Helper()
	var logBuf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, &slog.HandlerOptions{
		Level: slog.LevelDebug,
	}))
	cfg := config.Config{
		Port:            8080,
		LogLevel:        slog.LevelDebug,
		LogLevelRaw:     "debug",
		Env:             "test",
		Version:         "1.2.3",
		ShutdownTimeout: 5 * time.Second,
	}
	reg := metrics.NewRegistry(cfg.Version, cfg.Env)
	return New(cfg, logger, reg), &logBuf
}

func TestRootEndpoint(t *testing.T) {
	srv, logBuf := newTestServer(t)

	req := httptest.NewRequest(http.MethodGet, "/", nil)
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK, got %d", rec.Code)
	}

	var body map[string]string
	if err := json.NewDecoder(rec.Body).Decode(&body); err != nil {
		t.Fatalf("failed to decode JSON response: %v", err)
	}

	if body["message"] != "Hello from DevOps Task!" {
		t.Errorf("unexpected message: %q", body["message"])
	}
	if body["status"] != "running" {
		t.Errorf("unexpected status: %q", body["status"])
	}
	if body["version"] != "1.2.3" {
		t.Errorf("unexpected version: %q", body["version"])
	}

	// Verify structured JSON log line emitted to stdout buffer.
	var logEntry map[string]any
	if err := json.Unmarshal(bytes.TrimSpace(logBuf.Bytes()), &logEntry); err != nil {
		t.Fatalf("expected valid JSON log line, got %q: %v", logBuf.String(), err)
	}
	if logEntry["method"] != "GET" || logEntry["path"] != "/" {
		t.Errorf("unexpected log fields: %v", logEntry)
	}
	if _, ok := logEntry["duration_ms"]; !ok {
		t.Errorf("expected duration_ms in log entry: %v", logEntry)
	}
}

func TestRootMethodNotAllowedAndNotFound(t *testing.T) {
	srv, _ := newTestServer(t)

	postReq := httptest.NewRequest(http.MethodPost, "/", nil)
	postRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(postRec, postReq)
	if postRec.Code != http.StatusMethodNotAllowed {
		t.Errorf("expected 405 for POST /, got %d", postRec.Code)
	}

	unknownReq := httptest.NewRequest(http.MethodGet, "/does-not-exist", nil)
	unknownRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(unknownRec, unknownReq)
	if unknownRec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for unknown path, got %d", unknownRec.Code)
	}

	metricsReq := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	metricsRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(metricsRec, metricsReq)
	out := metricsRec.Body.String()

	if !strings.Contains(out, `http_request_errors_total{method="POST",path="/",status="405"} 1`) {
		t.Errorf("expected 405 error metric, got:\n%s", out)
	}
	if !strings.Contains(out, `http_request_errors_total{method="GET",path="unmatched",status="404"} 1`) {
		t.Errorf("expected 404 unmatched error metric, got:\n%s", out)
	}
}

func TestHealthEndpointAndShutdownState(t *testing.T) {
	srv, _ := newTestServer(t)

	req := httptest.NewRequest(http.MethodGet, "/health", nil)
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 when healthy, got %d", rec.Code)
	}

	var healthy map[string]string
	if err := json.NewDecoder(rec.Body).Decode(&healthy); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if healthy["status"] != "ok" {
		t.Errorf("expected status=ok, got %q", healthy["status"])
	}

	srv.SetShuttingDown()

	rec2 := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec2, httptest.NewRequest(http.MethodGet, "/health", nil))
	if rec2.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when shutting down, got %d", rec2.Code)
	}
}

func TestMetricsEndpoint(t *testing.T) {
	srv, _ := newTestServer(t)

	srv.Handler().ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, "/", nil))

	req := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 from /metrics, got %d", rec.Code)
	}

	body := rec.Body.String()
	for _, metric := range []string{
		"http_requests_total",
		"http_request_errors_total",
		"http_request_duration_seconds_bucket",
		"http_request_duration_seconds_sum",
		"http_request_duration_seconds_count",
	} {
		if !strings.Contains(body, metric) {
			t.Errorf("expected /metrics output to contain %q", metric)
		}
	}
}

func TestGracefulHTTPServerShutdown(t *testing.T) {
	srv, _ := newTestServer(t)
	httpSrv := srv.NewHTTPServer()

	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()

	if err := httpSrv.Shutdown(ctx); err != nil {
		t.Fatalf("expected clean shutdown on idle server, got %v", err)
	}
}
