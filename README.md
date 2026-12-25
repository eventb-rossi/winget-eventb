# winget-eventb

[WinGet](https://learn.microsoft.com/windows/package-manager/) manifests for the
[Event-B](https://www.event-b.org/) tools of [eventb-rossi](https://github.com/eventb-rossi):
the counterpart of the [Scoop bucket](https://github.com/eventb-rossi/scoop-eventb) and the
[Homebrew tap](https://github.com/eventb-rossi/homebrew-tap). The manifests are written and
tested here, then submitted to
[microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs).

## Install

```powershell
winget install Rossi.Rossi
winget install Rossi.EventBChecker
winget install Rossi.EventBAnimate
winget install Rossi.RodinBundle
```

Open a new terminal afterwards: the commands are added to `PATH`. winget installs what a
package depends on, so you do not need to install Java or the Visual C++ runtime yourself.

A package is available this way once its pull request to winget-pkgs is merged. Before
that, install it from a clone of this repository. The two settings need an administrator,
once per machine:

```powershell
winget settings --enable LocalManifestFiles
winget settings --enable LocalArchiveMalwareScanOverride
winget install --manifest manifests\r\Rossi\Rossi\0.3.0 --dependency-source winget --ignore-local-archive-malware-scan
```

The second setting and the last flag skip a check of the zip file's structure that winget
runs for local manifests only, and that the JAR files in the Java-based packages do not
pass.

## Packages

| Package | Commands | What it is | Notes |
|---|---|---|---|
| `Rossi.Rossi` | `rossi`, `eventb-language-server` | [Rossi](https://github.com/eventb-rossi/rossi) — Rust toolchain for Event-B: parser, checker, CLI and language server | Native; x64 + ARM64 |
| `Rossi.EventBChecker` | `eventb-checker` | [eventb-checker](https://github.com/eventb-rossi/eventb-checker) — standalone validator for Event-B models | Bundles its Java runtime; x64 + ARM64 |
| `Rossi.EventBAnimate` | `eventb-animate` | [Event-B Animate](https://github.com/eventb-rossi/eventb-animate) — animate and model-check Event-B models with ProB | Bundles its Java runtime and ProB; x64 |
| `Rossi.RodinBundle` | `rodin`, `rodinc` | [Rodin Bundle](https://github.com/eventb-rossi/Rodin-Bundle) — Rodin with SMT solvers, ProB, the Proof Obligation Cleaner and the Rossi bridge preinstalled | Needs Java 21+, installed with it; x64 |

Rodin gets no Start Menu entry, which winget's portable packages cannot create: start it
with `rodin` from a terminal or from the Run dialog (Win+R).
