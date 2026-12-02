package config

import (
	"log/slog"
	"testing"
	"time"
)

func TestLoadDefaults(t *testing.T) {
	t.Setenv("PORT", "")
	t.Setenv("LOG_LEVEL", "")
	t.Setenv("APP_ENV", "")
	t.Setenv("APP_VERSION", "")
	t.Setenv("SHUTDOWN_TIMEOUT", "")

	cfg, err := Load("1.2.3")
	if err != nil {
		t.Fatalf("expected no error, got %v", err)
	}

	if cfg.Port != 8080 {
		t.Errorf("expected Port=8080, got %d", cfg.Port)
	}
	if cfg.Addr() != ":8080" {
		t.Errorf("expected Addr=:8080, got %q", cfg.Addr())
	}
	if cfg.LogLevel != slog.LevelInfo {
		t.Errorf("expected LogLevel=INFO, got %v", cfg.LogLevel)
	}
	if cfg.Env != "development" {
		t.Errorf("expected Env=development, got %q", cfg.Env)
	}
	if cfg.Version != "1.2.3" {
		t.Errorf("expected Version=1.2.3, got %q", cfg.Version)
	}
	if cfg.ShutdownTimeout != 10*time.Second {
		t.Errorf("expected ShutdownTimeout=10s, got %v", cfg.ShutdownTimeout)
	}
}

func TestLoadOverrides(t *testing.T) {
	t.Setenv("PORT", "9090")
	t.Setenv("LOG_LEVEL", "  WARN ")
	t.Setenv("APP_ENV", "production")
	t.Setenv("APP_VERSION", "2.0.1")
	t.Setenv("SHUTDOWN_TIMEOUT", "25s")

	cfg, err := Load("1.0.0")
	if err != nil {
		t.Fatalf("expected no error, got %v", err)
	}

	if cfg.Port != 9090 {
		t.Errorf("expected Port=9090, got %d", cfg.Port)
	}
	if cfg.LogLevel != slog.LevelWarn {
		t.Errorf("expected LogLevel=WARN, got %v", cfg.LogLevel)
	}
	if cfg.Env != "production" {
		t.Errorf("expected Env=production, got %q", cfg.Env)
	}
	if cfg.Version != "2.0.1" {
		t.Errorf("expected Version=2.0.1, got %q", cfg.Version)
	}
	if cfg.ShutdownTimeout != 25*time.Second {
		t.Errorf("expected ShutdownTimeout=25s, got %v", cfg.ShutdownTimeout)
	}
}

func TestLoadValidationErrors(t *testing.T) {
	tests := []struct {
		name string
		env  map[string]string
	}{
		{name: "non-numeric port", env: map[string]string{"PORT": "abc"}},
		{name: "port zero", env: map[string]string{"PORT": "0"}},
		{name: "port out of range", env: map[string]string{"PORT": "70000"}},
		{name: "invalid log level", env: map[string]string{"LOG_LEVEL": "trace"}},
		{name: "invalid shutdown duration", env: map[string]string{"SHUTDOWN_TIMEOUT": "fast"}},
		{name: "negative shutdown duration", env: map[string]string{"SHUTDOWN_TIMEOUT": "-5s"}},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("PORT", "8080")
			t.Setenv("LOG_LEVEL", "info")
			t.Setenv("SHUTDOWN_TIMEOUT", "10s")
			for k, v := range tc.env {
				t.Setenv(k, v)
			}

			if _, err := Load("1.0.0"); err == nil {
				t.Fatalf("expected error for case %q, got nil", tc.name)
			}
		})
	}
}
