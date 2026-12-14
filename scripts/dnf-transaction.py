"""Check the selected DNF5 transaction before answering its only confirmation."""

import json
import re
import select
import subprocess
import sys

FEDORA = ("fedora", "updates")
METALINKS = {
    "fedora": "https://mirrors.fedoraproject.org/metalink?repo=fedora-45&arch=x86_64",
    "updates": "https://mirrors.fedoraproject.org/metalink?repo=updates-released-f45&arch=x86_64",
    "rpmfusion-free": "https://mirrors.rpmfusion.org/metalink?repo=free-fedora-45&arch=x86_64",
    "rpmfusion-free-updates": "https://mirrors.rpmfusion.org/metalink?repo=free-fedora-updates-released-45&arch=x86_64",
    "rpmfusion-nonfree": "https://mirrors.rpmfusion.org/metalink?repo=nonfree-fedora-45&arch=x86_64",
    "rpmfusion-nonfree-updates": "https://mirrors.rpmfusion.org/metalink?repo=nonfree-fedora-updates-released-45&arch=x86_64",
}
VENDORS = {
    "charm": "https://repo.charm.sh/yum/",
    "code": "https://packages.microsoft.com/yumrepos/vscode",
    "openai-chatgpt": "https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64",
    "antigravity-rpm": "https://us-central1-yum.pkg.dev/projects/antigravity-auto-updater-dev/antigravity-rpm",
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_repos(repos):
    # --repo and --from-repo enable named sources. Inspect the unmodified
    # effective configuration first, including overrides outside *.repo files.
    dump = subprocess.check_output(
        ["dnf5", "--no-plugins", "--cacheonly", "--dump-repo-config=" + ",".join(repos)],
        text=True,
    )
    configs = {}
    current = None
    for line in dump.splitlines():
        header = re.fullmatch(r'=+ "([^"]+)" repository configuration: =+', line)
        if header:
            name = header[1]
            require(name in repos and name not in configs, "ambiguous repository")
            current = configs[name] = {}
        elif line:
            key, _, value = line.partition(" = ")
            require(current is not None and key not in current, "invalid DNF configuration")
            current[key] = value

    for repo in repos:
        cfg = configs.get(repo, {})
        require(all(cfg.get(key) == "1" for key in ("enabled", "sslverify", "pkg_gpgcheck", "gpgcheck")),
                f"{repo} unavailable, disabled or unverified")
        require(cfg.get("metalink") == METALINKS.get(repo, "") and
                cfg.get("baseurl") == VENDORS.get(repo, "") and cfg.get("mirrorlist") == "",
                f"unexpected source for {repo}")


def check_plan(output, package, targets, repos):
    # Fail closed on other locales, truncated columns, additional actions
    # (including replacements) or extra prompts. DNF5 prints an explicit epoch.
    rows = [" ".join(line.split()) for line in output.splitlines() if line.strip()]
    require(rows[:2] == ["Package Arch Version Repository Size", "Installing:"],
            "unexpected DNF transaction header")
    require(rows[-2:-1] == ["Transaction Summary:"], "missing transaction summary")
    dependency = False
    build = None
    count = 0
    for row in rows[2:-2]:
        if row in ("Installing dependencies:", "Installing weak dependencies:"):
            dependency = True
            continue
        fields = row.split()
        require(len(fields) == 6, "unexpected DNF action")
        name, arch, evr, repo, _, _ = fields
        require(repo in repos and arch in ("x86_64", "noarch", "i686") and
                re.fullmatch(r"[0-9]+:[^\s-]+-[^\s-]+", evr),
                "unknown package source or version")
        if not dependency:
            require(build is None and name == package and repo in targets, "unexpected RPM target")
            build = (f"{name}-{evr.removeprefix('0:')}.{arch}", repo)
        else:
            require(name != package, "ambiguous RPM target")
        count += 1
    require(build and re.fullmatch(fr"Installing: {count} packages?", rows[-1]),
            "unexpected DNF transaction summary")
    return build


def transaction(source):
    package = source["package"]
    repo = source.get("repo", "fedora")
    if repo == "fedora":
        targets = FEDORA
    elif repo in ("rpmfusion-free", "rpmfusion-nonfree"):
        targets = (repo, repo + "-updates")
    elif repo in VENDORS:
        targets = (repo,)
    else:
        # No COPR project has an approved project-to-repository mapping.
        raise ValueError(f"unapproved repository {repo}")
    repos = FEDORA if targets == FEDORA else FEDORA + targets
    check_repos(repos)
    command = [
        "sudo", "LC_ALL=C", "DNF5_FORCE_INTERACTIVE=1", "DNF5_FORCE_COLUMNS=512",
        "dnf5", "--no-plugins", "--quiet", "--repo=" + ",".join(repos),
        "--setopt=color=never", "--setopt=assumeyes=0", "--setopt=defaultyes=0",
        "--setopt=tsflags=", "--setopt=*.gpgkey=", "--setopt=*.auto_import_local_keys=0",
        "--setopt=*.pkg_gpgcheck=1", "--setopt=*.sslverify=1", "--setopt=*.skip_if_unavailable=0",
        "install", "--no-allow-downgrade",
    ]
    if targets != repos:
        command.append("--from-repo=" + ",".join(targets))
    command.extend(["--", package])
    confirm(command, package, targets, repos)


def confirm(command, package, targets, repos):
    # Inspect the pending operation itself. Never solve once for display
    # and run a second, potentially different transaction with assumeyes.
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as process:
        pending = bytearray()
        accept = False
        try:
            prompt = b"Is this ok [y/N]: "
            while not pending.endswith(prompt):
                require(select.select([process.stdout], [], [], 120)[0], "DNF confirmation timed out")
                chunk = process.stdout.read1(65536)
                if not chunk:
                    break
                pending.extend(chunk)
                require(len(pending) <= 2**20, "oversized DNF transaction")
                if pending.endswith(b"[y/N]: "):
                    break
            require(pending.endswith(prompt), "DNF did not request transaction confirmation")
            table = pending[:-len(prompt)].removesuffix(b"\x1b[?25h").decode()
            build, repo = check_plan(table, package, targets, repos)
            check_repos(repos)
            print(build, repo, sep="\t", flush=True)
            # Bash checks the catalog and re-audits before authorizing this build.
            accept = sys.stdin.readline() == "install\n"
        finally:
            process.communicate(b"y\n" if accept else b"")
            if process.returncode < 0 or process.returncode >= 128:
                sys.exit(130)
        require(accept and process.returncode == 0, "DNF transaction not completed")


if __name__ == "__main__":
    try:
        transaction(json.loads(sys.argv[1]))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"app-installer: {error}")
