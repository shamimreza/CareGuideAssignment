package metrics

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestRegistryObserveAndRender(t *testing.T) {
	reg := NewRegistry("1.0.0", "test")

	reg.ObserveRequest(http.MethodGet, "/", http.StatusOK, 12*time.Millisecond)
	reg.ObserveRequest(http.MethodGet, "/", http.StatusOK, 80*time.Millisecond)
	reg.ObserveRequest(http.MethodGet, "unmatched", http.StatusNotFound, 4*time.Millisecond)

	out := reg.Render()

	expectedSubstrings := []string{
		`app_info{version="1.0.0",env="test"} 1`,
		`# TYPE http_requests_total counter`,
		`http_requests_total{method="GET",path="/",status="200"} 2`,
		`http_requests_total{method="GET",path="unmatched",status="404"} 1`,
		`# TYPE http_request_errors_total counter`,
		`http_request_errors_total{method="GET",path="unmatched",status="404"} 1`,
		`# TYPE http_request_duration_seconds histogram`,
		`http_request_duration_seconds_bucket{method="GET",path="/",le="0.01"} 0`,
		`http_request_duration_seconds_bucket{method="GET",path="/",le="0.025"} 1`,
		`http_request_duration_seconds_bucket{method="GET",path="/",le="0.1"} 2`,
		`http_request_duration_seconds_bucket{method="GET",path="/",le="+Inf"} 2`,
		`http_request_duration_seconds_count{method="GET",path="/"} 2`,
	}

	for _, want := range expectedSubstrings {
		if !strings.Contains(out, want) {
			t.Errorf("metrics output missing %q\nfull output:\n%s", want, out)
		}
	}

	if strings.Contains(out, `http_request_errors_total{method="GET",path="/",status="200"}`) {
		t.Errorf("200 OK request should not increment http_request_errors_total")
	}
}

func TestRegistryLabelEscaping(t *testing.T) {
	reg := NewRegistry(`1.0"beta\1`+"\n", "prod")
	out := reg.Render()

	want := `app_info{version="1.0\"beta\\1\n",env="prod"} 1`
	if !strings.Contains(out, want) {
		t.Errorf("expected escaped label %q, got:\n%s", want, out)
	}
}

func TestRegistryHandlerHeaders(t *testing.T) {
	reg := NewRegistry("1.0.0", "test")
	req := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	rec := httptest.NewRecorder()

	reg.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	ct := rec.Header().Get("Content-Type")
	if !strings.HasPrefix(ct, "text/plain; version=0.0.4") {
		t.Errorf("unexpected Content-Type %q", ct)
	}
}

func TestRegistryConcurrentAccess(t *testing.T) {
	reg := NewRegistry("1.0.0", "test")
	var wg sync.WaitGroup

	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 50; j++ {
				reg.ObserveRequest(http.MethodGet, "/", http.StatusOK, time.Millisecond)
				_ = reg.Render()
			}
		}()
	}
	wg.Wait()

	out := reg.Render()
	if !strings.Contains(out, `http_requests_total{method="GET",path="/",status="200"} 1000`) {
		t.Errorf("expected 1000 concurrent requests recorded, got:\n%s", out)
	}
}
