# Infrastructure Agent Instructions

This repository owns environment-level operations for TerraHorse.

- Keep secrets, credentials, Cloudflare tunnel JSON, resolved environment files, and test artifacts outside Git.
- Do not change production DNS, tunnels, Saleor scopes, or cloud resources while working on E2E support.
- Use `terrahorse-web-e2e` for the Compose project, `terrahorse-e2e` for the Saleor channel and Cloudflare tunnel, and `e2e.terrahorse.lt` for the storefront hostname. Keep E2E rollback explicit and narrowly scoped. See [E2E infrastructure](README.md#e2e-infrastructure).
- Use small, reviewable scripts with preflight checks and fail closed on an unexpected target.
- Do not add Terraform, AWS, or production deployment structure unless a separately approved task requires it.
