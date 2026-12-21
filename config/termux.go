package config

import (
	"os"
	"runtime"
	"strings"
)

// IsTermuxOrAndroid reports whether the process runs under Termux or Android
// more generally. Those environments have no Docker daemon, no root-owned
// service manager and a single application UID, so the Docker-backed agent
// sandbox and the root privilege drop cannot work there; ARTEX runs in its
// explicit degraded local-execution mode instead (see TERMUX.md).
//
// Detection uses the Go runtime (GOOS=android builds) and the environment
// Termux sets for its shells: TERMUX_VERSION, and PREFIX/HOME under the
// app's /data/data/com.termux/ tree. A desktop TERMUX_VERSION lookalike is
// not enough on its own for the path checks: they require the com.termux
// directory component, so a stray PREFIX on a workstation does not flip
// the defaults.
func IsTermuxOrAndroid() bool {
	return isTermuxOrAndroid(runtime.GOOS, os.Getenv)
}

func isTermuxOrAndroid(goos string, getenv func(string) string) bool {
	if goos == "android" {
		return true
	}
	if strings.TrimSpace(getenv("TERMUX_VERSION")) != "" {
		return true
	}
	for _, key := range []string{"PREFIX", "HOME"} {
		v := getenv(key)
		if strings.Contains(v, "/com.termux/") || strings.HasSuffix(v, "/com.termux") {
			return true
		}
	}
	return false
}
