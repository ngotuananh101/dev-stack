# Go tools on PATH

Make commands installed with `go install` available in new Linux and Windows shells after installing or changing Go versions. Keep the SDK's own `GOROOT` and `bin` wiring intact.

## Approaches

A fixed home-relative `go/bin` misses custom settings. Running `go env` on each shell startup depends on Go remaining installed. Instead query the newly installed SDK once, use `GOBIN` when set or the first `GOPATH` entry plus `bin`, and append the resolved directory without duplicates. Reuse the user PATH service. Preserve existing command precedence and quote literal paths in shell profiles.

A failed query should warn without breaking the SDK. Do not set `GOPATH` or `GOBIN`, delete user tools, or remove their shared PATH entry when uninstalling an SDK. Use fake processes and temporary profiles for verification.
