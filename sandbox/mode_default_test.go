package sandbox

import "testing"

// This fork deploys without Docker (see TERMUX.md): an unset ARTEX_SANDBOX
// defaults to local execution ("off") on every platform, instead of
// "required" in the upstream server deployment. An explicit value always
// wins: "required" stays available to an operator who runs an external
// artex-runner deliberately.
func TestModeFromEnvDefaultsOff(t *testing.T) {
	// Hermetic environment: no Termux variables may leak in from the
	// machine running the suite (the default no longer depends on them,
	// but keep the test independent of the host either way).
	t.Setenv("TERMUX_VERSION", "")
	t.Setenv("PREFIX", "/usr/local")
	t.Setenv("HOME", "/home/artex-test")

	t.Setenv(EnvSandboxMode, "")
	if m, err := ModeFromEnv(); err != nil || m != ModeOff {
		t.Fatalf("unset %s = %q, %v; want %q", EnvSandboxMode, m, err, ModeOff)
	}

	// The default is the same inside Termux.
	t.Setenv("TERMUX_VERSION", "0.118.3")
	if m, err := ModeFromEnv(); err != nil || m != ModeOff {
		t.Fatalf("unset %s on Termux = %q, %v; want %q", EnvSandboxMode, m, err, ModeOff)
	}

	// Explicit values are always honored as-is.
	t.Setenv(EnvSandboxMode, "required")
	if m, err := ModeFromEnv(); err != nil || m != ModeRequired {
		t.Fatalf("explicit required = %q, %v; want %q", m, err, ModeRequired)
	}
	t.Setenv(EnvSandboxMode, "off")
	if m, err := ModeFromEnv(); err != nil || m != ModeOff {
		t.Fatalf("explicit off = %q, %v; want %q", m, err, ModeOff)
	}
	t.Setenv(EnvSandboxMode, "bogus")
	if _, err := ModeFromEnv(); err == nil {
		t.Fatalf("%s=bogus accepted, want an error", EnvSandboxMode)
	}
}
