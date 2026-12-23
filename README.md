# Linux Network Doctor

[![Automated checks](https://github.com/cuzzaintit321/linux-network-doctor/actions/workflows/checks.yml/badge.svg)](https://github.com/cuzzaintit321/linux-network-doctor/actions/workflows/checks.yml)

![linux-network-doctor project banner](docs/project-banner.webp)

A **Bash** command-line tool for read-only Linux network troubleshooting. Checks interface state, the IPv4 default route, system name resolution, and optional HTTPS connectivity.

## Engineering overview

A read-only diagnostic sequence that separates link/interface state, routing, name resolution and optional HTTPS evidence. Results use explicit skipped and failure states instead of equating a single successful check with end-to-end connectivity.

**Source map**

- [`netcheck.sh`](netcheck.sh) — Diagnostic CLI.
- [`tests`](tests) — Shell and behavior tests.
- [`docs`](docs) — Project documentation.

## Run

```bash
bash netcheck.sh
bash netcheck.sh --target example.com --https
```

Requires Linux, Bash 4.2+, and coreutils `timeout`. Individual checks need `ip`, `getent`, and (for HTTPS) `curl`. On Fedora the `ip` package is `iproute`; on Ubuntu it is `iproute2`. Missing commands produce SKIP rather than an invented success. No Python, Node, root privileges, or configuration changes are needed to run the tool.

Default behavior checks the system resolver against `example.com`, so it can send a name lookup through your configured resolver. `--target` selects one hostname or canonical dotted-decimal IPv4 address. For four-part numeric targets, octets must be 0–255 with no leading zeros, so malformed IP literals cannot be mistaken for DNS names. `--https` additionally performs a single HTTPS GET to that host's root path; it verifies TLS, does not follow redirects, and ignores `.curlrc` and proxy settings. Use a host you are permitted to contact. It is not a port scanner or network sweep.

## What the results mean

| Check | Evidence | Limits |
| --- | --- | --- |
| Interfaces | Non-loopback interface administratively up | Does not prove carrier, an IP address, or connectivity |
| IPv4 route | Main-table default route exists | Does not prove reachability; IPv6-only/policy routing can work without it |
| Name resolution | System resolver returns IPv4 records | Can use `/etc/hosts` or cache; numeric targets do not exercise DNS |
| HTTPS (optional) | TLS verified and HTTP 2xx/3xx returned | Redirect destinations are not checked; proxy-only networks may fail direct access |

HTTP 4xx/5xx results are warnings with an explicit reminder that a server response is not proof of a network failure. IPv6 target syntax, policy-route inspection, latency measurements, and service-specific diagnosis are outside this version's scope.

Each command has a bounded wait: interface/route inspection 5 seconds each, resolution 8 seconds, HTTPS 12 seconds. Sequential checks can take approximately 30 seconds. Exits: **0** all requested checks passed; **1** one or more warnings; **2** invalid input, report-file failure, a missing timeout utility, or skipped checks without other warnings.

## Save a report

```bash
mkdir -p reports
bash netcheck.sh --https --report reports/home.report.txt
```

Choose a new filename; existing files and symlinks are not overwritten. A saved report preserves the diagnostic exit status, so a report can be created while the command exits 1 or 2. Reports include a timestamp, target, and check results, and use private creation permissions. They omit raw IP addresses, route details, and interface names. A custom target can still identify a private service: review reports before sharing. Store reports under the ignored `reports/` folder; do not commit private diagnostic output.

## Test

```bash
bash -n netcheck.sh tests/run.sh publish.sh
bash tests/run.sh
```

Seventeen deterministic Bash scenarios test healthy results, missing links/routes, name lookup failures, HTTP errors, TLS failures, invalid arguments/hostnames, report creation, and overwrite refusal. Command fixtures replace `ip`, `getent`, `curl`, and `timeout`; tests make **no network requests**. The fixtures do not verify real timeout enforcement or command compatibility on every Linux distribution. ShellCheck is not installed in the preparation environment; syntax checks and behavioral tests are the completed validation. The included GitHub Actions workflow runs the same checks after publishing.

## Publish

With your GitHub CLI already signed in:

```bash
bash publish.sh
```

This creates public repository `cuzzaintit321/linux-network-doctor`, adds the repository description, and pushes the code. It stops if a local Git checkout or the remote repository already exists. Inspect any partially completed publication before retrying. This repository includes a proprietary [LICENSE](LICENSE). Public availability does not grant permission to redistribute or commercially reuse its original material; review the license and contact the author for separate commercial terms.

## Skills demonstrated

Bash argument handling, exit codes, subprocess time limits, conservative file output, Linux network diagnostics, fixture testing, and GitHub Actions. This is a portfolio troubleshooting aid, not a claim of professional incident response or production deployment.

## Commercial Licensing

Original proprietary material is reserved to Jason Paul Edwards. Commercial use, redistribution, resale and white-label licensing require prior written authorization and agreed licensing fees, except where existing licenses, applicable law or GitHub terms permit otherwise. Third-party materials retain their respective licenses.

For pricing and licensing inquiries, visit [jasonpauledwards.com](https://jasonpauledwards.com/). See [LICENSE](LICENSE) for applicable terms.
