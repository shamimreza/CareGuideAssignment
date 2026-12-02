package metrics

import (
	"fmt"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

var defaultBuckets = []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10}

type requestKey struct {
	method string
	path   string
	status string
}

type durationKey struct {
	method string
	path   string
}

type histogramData struct {
	bucketCounts []uint64
	sum          float64
	count        uint64
}

// Registry stores application Prometheus metrics in memory with zero external dependencies.
type Registry struct {
	mu        sync.RWMutex
	startTime time.Time
	version   string
	env       string
	buckets   []float64

	requests  map[requestKey]uint64
	errors    map[requestKey]uint64
	durations map[durationKey]*histogramData
}

// NewRegistry creates a new thread-safe Prometheus metrics registry.
func NewRegistry(version, env string) *Registry {
	buckets := make([]float64, len(defaultBuckets))
	copy(buckets, defaultBuckets)

	return &Registry{
		startTime: time.Now(),
		version:   version,
		env:       env,
		buckets:   buckets,
		requests:  make(map[requestKey]uint64),
		errors:    make(map[requestKey]uint64),
		durations: make(map[durationKey]*histogramData),
	}
}

// ObserveRequest records a completed HTTP request in counters and the latency histogram.
func (r *Registry) ObserveRequest(method, path string, status int, duration time.Duration) {
	statusStr := strconv.Itoa(status)
	reqKey := requestKey{method: method, path: path, status: statusStr}
	durKey := durationKey{method: method, path: path}
	seconds := duration.Seconds()

	r.mu.Lock()
	defer r.mu.Unlock()

	r.requests[reqKey]++
	if status >= 400 {
		r.errors[reqKey]++
	}

	hist, ok := r.durations[durKey]
	if !ok {
		hist = &histogramData{
			bucketCounts: make([]uint64, len(r.buckets)),
		}
		r.durations[durKey] = hist
	}

	// Store cumulative bucket counts directly so exposition is a simple read.
	for i, upper := range r.buckets {
		if seconds <= upper {
			hist.bucketCounts[i]++
		}
	}
	hist.sum += seconds
	hist.count++
}

// Handler returns an http.Handler serving metrics in Prometheus text exposition format (0.0.4).
func (r *Registry) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(r.Render()))
	})
}

// Render formats all registered metrics in Prometheus text exposition format.
func (r *Registry) Render() string {
	r.mu.RLock()
	defer r.mu.RUnlock()

	var sb strings.Builder

	sb.WriteString("# HELP app_info Static application metadata.\n")
	sb.WriteString("# TYPE app_info gauge\n")
	fmt.Fprintf(&sb, "app_info{version=\"%s\",env=\"%s\"} 1\n", escapeLabel(r.version), escapeLabel(r.env))

	sb.WriteString("# HELP app_uptime_seconds Time elapsed since the application started.\n")
	sb.WriteString("# TYPE app_uptime_seconds gauge\n")
	fmt.Fprintf(&sb, "app_uptime_seconds %g\n", time.Since(r.startTime).Seconds())

	sb.WriteString("# HELP http_requests_total Total number of HTTP requests processed.\n")
	sb.WriteString("# TYPE http_requests_total counter\n")
	for _, k := range sortedRequestKeys(r.requests) {
		fmt.Fprintf(&sb, "http_requests_total{method=\"%s\",path=\"%s\",status=\"%s\"} %d\n",
			escapeLabel(k.method), escapeLabel(k.path), escapeLabel(k.status), r.requests[k])
	}

	sb.WriteString("# HELP http_request_errors_total Total number of HTTP requests resulting in 4xx or 5xx responses.\n")
	sb.WriteString("# TYPE http_request_errors_total counter\n")
	for _, k := range sortedRequestKeys(r.errors) {
		fmt.Fprintf(&sb, "http_request_errors_total{method=\"%s\",path=\"%s\",status=\"%s\"} %d\n",
			escapeLabel(k.method), escapeLabel(k.path), escapeLabel(k.status), r.errors[k])
	}

	sb.WriteString("# HELP http_request_duration_seconds HTTP request latency distributions in seconds.\n")
	sb.WriteString("# TYPE http_request_duration_seconds histogram\n")
	for _, k := range sortedDurationKeys(r.durations) {
		hist := r.durations[k]
		m := escapeLabel(k.method)
		p := escapeLabel(k.path)
		for i, upper := range r.buckets {
			fmt.Fprintf(&sb, "http_request_duration_seconds_bucket{method=\"%s\",path=\"%s\",le=\"%s\"} %d\n",
				m, p, strconv.FormatFloat(upper, 'g', -1, 64), hist.bucketCounts[i])
		}
		fmt.Fprintf(&sb, "http_request_duration_seconds_bucket{method=\"%s\",path=\"%s\",le=\"+Inf\"} %d\n",
			m, p, hist.count)
		fmt.Fprintf(&sb, "http_request_duration_seconds_sum{method=\"%s\",path=\"%s\"} %g\n",
			m, p, hist.sum)
		fmt.Fprintf(&sb, "http_request_duration_seconds_count{method=\"%s\",path=\"%s\"} %d\n",
			m, p, hist.count)
	}

	return sb.String()
}

func sortedRequestKeys(m map[requestKey]uint64) []requestKey {
	keys := make([]requestKey, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].method != keys[j].method {
			return keys[i].method < keys[j].method
		}
		if keys[i].path != keys[j].path {
			return keys[i].path < keys[j].path
		}
		return keys[i].status < keys[j].status
	})
	return keys
}

func sortedDurationKeys(m map[durationKey]*histogramData) []durationKey {
	keys := make([]durationKey, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].method != keys[j].method {
			return keys[i].method < keys[j].method
		}
		return keys[i].path < keys[j].path
	})
	return keys
}

func escapeLabel(v string) string {
	// Prometheus text format 0.0.4 requires \, \n, and " to be escaped inside label values.
	v = strings.ReplaceAll(v, "\\", "\\\\")
	v = strings.ReplaceAll(v, "\n", "\\n")
	v = strings.ReplaceAll(v, "\"", "\\\"")
	return v
}
