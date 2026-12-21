package config

import "testing"

func termuxEnv(pairs map[string]string) func(string) string {
	return func(key string) string { return pairs[key] }
}

func TestIsTermuxOrAndroid(t *testing.T) {
	cases := []struct {
		name string
		goos string
		env  map[string]string
		want bool
	}{
		{"linux workstation", "linux", map[string]string{}, false},
		{"darwin workstation", "darwin", map[string]string{"HOME": "/Users/dev"}, false},
		{"android GOOS", "android", map[string]string{}, true},
		{"TERMUX_VERSION set", "linux", map[string]string{"TERMUX_VERSION": "0.118.3"}, true},
		{"blank TERMUX_VERSION", "linux", map[string]string{"TERMUX_VERSION": "  "}, false},
		{"termux PREFIX", "linux", map[string]string{"PREFIX": "/data/data/com.termux/files/usr"}, true},
		{"termux HOME", "linux", map[string]string{"HOME": "/data/data/com.termux/files/home"}, true},
		{"com.termux as infix of a longer name", "linux", map[string]string{"PREFIX": "/opt/com.termux-tools/usr"}, false},
		{"unrelated PREFIX", "linux", map[string]string{"PREFIX": "/usr/local"}, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := isTermuxOrAndroid(tc.goos, termuxEnv(tc.env)); got != tc.want {
				t.Fatalf("isTermuxOrAndroid(%q, %v) = %v, want %v", tc.goos, tc.env, got, tc.want)
			}
		})
	}
}
