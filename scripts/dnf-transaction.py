"""Check the selected DNF5 transaction before answering its only confirmation."""

import fcntl
import hashlib
import json
import os
import re
import select
import shutil
import stat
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
        require(arch in ("x86_64", "noarch", "i686") and
                re.fullmatch(r"[0-9]+:[^\s-]+-[^\s-]+", evr),
                "unknown architecture or version")
        if not dependency:
            require(build is None and name == package and repo in targets, "unexpected RPM target")
            build = (f"{name}-{evr.removeprefix('0:')}.{arch}", repo)
        else:
            require(name != package and repo in repos, "unexpected dependency or origin")
        count += 1
    require(build and re.fullmatch(fr"Installing: {count} packages?", rows[-1]),
            "unexpected DNF transaction summary")
    return build


def local_rpm(source, payload, digest):
    # sudo closes inherited descriptors. Keep an immutable copy open in this
    # process so RPM and DNF read the very same bytes, even if staging changes.
    with os.fdopen(os.memfd_create("app-installer", os.MFD_ALLOW_SEALING), "w+b") as sealed:
        fd = os.open(payload, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as asset:
            require(stat.S_ISREG(os.fstat(fd).st_mode), "invalid staged RPM")
            shutil.copyfileobj(asset, sealed)
        sealed.flush()
        fcntl.fcntl(sealed, fcntl.F_ADD_SEALS, fcntl.F_SEAL_WRITE | fcntl.F_SEAL_GROW |
                    fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_SEAL)
        sealed.seek(0)
        require(hashlib.file_digest(sealed, "sha256").hexdigest() == digest, "staged RPM changed")
        path = f"/proc/{os.getpid()}/fd/{sealed.fileno()}"
        subprocess.run(["rpmkeys", "--define", "_pkgverify_level all", "--checksig", "--", path],
                       check=True, stdout=subprocess.DEVNULL)
        fields = subprocess.check_output(
            ["rpm", "-qp", "--qf", r"%{NAME}\t%{ARCH}\t%{NEVRA}\n", "--", path], text=True
        ).rstrip("\n").split("\t")
        require(len(fields) == 3 and fields[0] == source["package"] and
                fields[1] in ("x86_64", "noarch") and fields[2].endswith("." + fields[1]),
                "unexpected RPM name or architecture")
        # DNF5 recognizes local file URLs by their .rpm suffix. The query
        # binds its cache name to the digest without altering the proc path.
        transaction(source, f"file://{path}?{digest}.rpm", fields[2])


def transaction(source, local_url=None, artifact=None):
    package = source["package"]
    repo = source.get("repo", "fedora")
    if local_url:
        targets = ("@commandline",)
    elif repo == "fedora":
        targets = FEDORA
    elif repo in ("rpmfusion-free", "rpmfusion-nonfree"):
        targets = (repo, repo + "-updates")
    elif repo in VENDORS:
        targets = (repo,)
    else:
        # No COPR project has an approved project-to-repository mapping.
        raise ValueError(f"unapproved repository {repo}")
    repos = FEDORA if local_url or targets == FEDORA else FEDORA + targets
    check_repos(repos)
    command = [
        "sudo", "LC_ALL=C", "DNF5_FORCE_INTERACTIVE=1", "DNF5_FORCE_COLUMNS=512",
        "dnf5", "--no-plugins", "--quiet", "--repo=" + ",".join(repos),
        "--setopt=color=never", "--setopt=assumeyes=0", "--setopt=defaultyes=0",
        "--setopt=tsflags=", "--setopt=*.gpgkey=", "--setopt=*.auto_import_local_keys=0",
        "--setopt=*.pkg_gpgcheck=1", "--setopt=*.sslverify=1", "--setopt=*.skip_if_unavailable=0",
    ]
    if local_url:
        command.append("--setopt=localpkg_gpgcheck=1")
    command.extend(["install", "--no-allow-downgrade"])
    if not local_url and targets != repos:
        command.append("--from-repo=" + ",".join(targets))
    command.extend(["--", local_url or package])
    confirm(command, package, targets, repos, artifact)


def read_transaction_table(stream):
    # Stop on any yes/no prompt so an unexpected question fails immediately.
    pending = bytearray()
    while not pending.endswith(b"[y/N]: "):
        require(select.select([stream], [], [], 120)[0], "DNF confirmation timed out")
        chunk = stream.read1(65536)
        if not chunk:
            break
        pending.extend(chunk)
        require(len(pending) <= 2**20, "oversized DNF transaction")

    prompt = b"Is this ok [y/N]: "
    require(pending.endswith(prompt), "DNF did not request transaction confirmation")
    return pending.removesuffix(prompt).removesuffix(b"\x1b[?25h").decode()


def confirm(command, package, targets, repos, artifact):
    # Inspect the pending operation itself. Never solve once for display
    # and run a second, potentially different transaction with assumeyes.
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as process:
        accept = False
        try:
            table = read_transaction_table(process.stdout)
            build, repo = check_plan(table, package, targets, repos)
            require(artifact is None or build == artifact, "DNF did not select the verified RPM build")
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
        source = json.loads(sys.argv[1])
        if source["type"] == "download":
            require(source["format"] == "rpm" and len(sys.argv) == 4, "missing local RPM")
            local_rpm(source, sys.argv[2], sys.argv[3])
        else:
            require(source["type"] == "dnf" and len(sys.argv) == 2, "invalid DNF request")
            transaction(source)
    except subprocess.CalledProcessError as error:
        if error.returncode < 0 or error.returncode >= 128:
            sys.exit(130)
        sys.exit(f"app-installer: {error.cmd[0]} verification failed")
    except (OSError, ValueError) as error:
        sys.exit(f"app-installer: {error}")
