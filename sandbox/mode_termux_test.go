package sandbox

import "testing"

// On Termux/Android there is no Docker daemon for artex-runner to talk to,
// so an unset ARTEX_SANDBOX defaults to the explicit degraded local mode
// instead of "required" (which would refuse every task). An explicit value
// always wins, on every platform.
func TestModeFromEnvDefaultsOffOnTermux(t *testing.T) {
	// Hermetic non-Termux environment for the "required" cases, whatever
	// machine the test suite happens to run on.
	t.Setenv("TERMUX_VERSION", "")
	t.Setenv("PREFIX", "/usr/local")
	t.Setenv("HOME", "/home/artex-test")

	t.Setenv(EnvSandboxMode, "")
	if m, err := ModeFromEnv(); err != nil || m != ModeRequired {
		t.Fatalf("unset %s off Termux = %q, %v; want %q", EnvSandboxMode, m, err, ModeRequired)
	}

	t.Setenv("TERMUX_VERSION", "0.118.3")
	if m, err := ModeFromEnv(); err != nil || m != ModeOff {
		t.Fatalf("unset %s on Termux = %q, %v; want %q", EnvSandboxMode, m, err, ModeOff)
	}

	// Explicit values are never overridden by platform detection.
	t.Setenv(EnvSandboxMode, "required")
	if m, err := ModeFromEnv(); err != nil || m != ModeRequired {
		t.Fatalf("explicit required on Termux = %q, %v; want %q", m, err, ModeRequired)
	}
	t.Setenv(EnvSandboxMode, "off")
	t.Setenv("TERMUX_VERSION", "")
	t.Setenv("PREFIX", "/data/data/com.termux/files/usr")
	if m, err := ModeFromEnv(); err != nil || m != ModeOff {
		t.Fatalf("explicit off on Termux PREFIX = %q, %v; want %q", m, err, ModeOff)
	}
}
