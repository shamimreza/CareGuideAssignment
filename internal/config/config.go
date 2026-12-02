package config

import (
	"fmt"
	"log/slog"
	"os"
	"strconv"
	"strings"
	"time"
)

// Config holds runtime configuration loaded from environment variables.
type Config struct {
	Port            int
	LogLevel        slog.Level
	LogLevelRaw     string
	Env             string
	Version         string
	ShutdownTimeout time.Duration
}

// Load reads configuration from environment variables and validates all values.
func Load(defaultVersion string) (Config, error) {
	portStr := getEnvOrDefault("PORT", "8080")
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return Config{}, fmt.Errorf("invalid PORT %q: must be an integer between 1 and 65535", portStr)
	}

	logLevelRaw := strings.ToLower(strings.TrimSpace(getEnvOrDefault("LOG_LEVEL", "info")))
	logLevel, err := parseLogLevel(logLevelRaw)
	if err != nil {
		return Config{}, err
	}

	env := strings.TrimSpace(getEnvOrDefault("APP_ENV", "development"))
	if env == "" {
		env = "development"
	}

	version := strings.TrimSpace(os.Getenv("APP_VERSION"))
	if version == "" {
		version = strings.TrimSpace(defaultVersion)
	}
	if version == "" {
		version = "1.0.0"
	}

	shutdownStr := getEnvOrDefault("SHUTDOWN_TIMEOUT", "10s")
	shutdownTimeout, err := time.ParseDuration(shutdownStr)
	if err != nil || shutdownTimeout <= 0 {
		return Config{}, fmt.Errorf("invalid SHUTDOWN_TIMEOUT %q: must be a positive duration", shutdownStr)
	}

	return Config{
		Port:            port,
		LogLevel:        logLevel,
		LogLevelRaw:     logLevelRaw,
		Env:             env,
		Version:         version,
		ShutdownTimeout: shutdownTimeout,
	}, nil
}

// Addr returns the TCP listen address in ":<port>" form.
func (c Config) Addr() string {
	return fmt.Sprintf(":%d", c.Port)
}

func getEnvOrDefault(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok && strings.TrimSpace(v) != "" {
		return strings.TrimSpace(v)
	}
	return fallback
}

func parseLogLevel(level string) (slog.Level, error) {
	switch level {
	case "debug":
		return slog.LevelDebug, nil
	case "info":
		return slog.LevelInfo, nil
	case "warn", "warning":
		return slog.LevelWarn, nil
	case "error":
		return slog.LevelError, nil
	default:
		return slog.LevelInfo, fmt.Errorf("invalid LOG_LEVEL %q: must be debug, info, warn, or error", level)
	}
}
