"""Copy one executable from a verified TAR or ZIP into private staging."""

import shutil
import stat
import sys
import tarfile
import zipfile
from pathlib import PurePosixPath, PureWindowsPath


def select_member(entries, basename):
    seen = set()
    match = None
    for entry in entries:
        if isinstance(entry, zipfile.ZipInfo):
            name = entry.orig_filename
            directory = entry.is_dir()
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if kind and kind != (stat.S_IFDIR if directory else stat.S_IFREG):
                raise ValueError("link or special ZIP entry")
        else:
            name = entry.name
            directory = entry.isdir()
            if not directory and (entry.type not in (tarfile.REGTYPE, tarfile.AREGTYPE)
                                  or entry.sparse is not None):
                raise ValueError("link or special TAR entry")

        path = PurePosixPath(name)
        if (not name or "\x00" in name or "\\" in name or PureWindowsPath(name).anchor
                or ".." in path.parts or path in seen):
            raise ValueError("unsafe or repeated archive path")
        seen.add(path)
        if not directory and path.name == basename:
            if match is not None:
                raise ValueError("ambiguous executable")
            match = entry
    if match is None:
        raise ValueError("missing executable")
    return match


def extract(archive, basename, destination):
    # Validate every header before opening the output. No member name is
    # ever used as a filesystem destination or passed to a shell.
    is_zip = zipfile.is_zipfile(archive)
    with (zipfile.ZipFile(archive) if is_zip else tarfile.open(archive)) as bundle:
        member = select_member(bundle.infolist() if is_zip else bundle, basename)
        reader = bundle.open if is_zip else bundle.extractfile
        with reader(member) as source, open(destination, "xb") as output:
            shutil.copyfileobj(source, output)


if __name__ == "__main__":
    try:
        extract(*sys.argv[1:])
    except (OSError, EOFError, ValueError, RuntimeError, tarfile.TarError, zipfile.BadZipFile) as error:
        sys.exit(f"archive: {error}")
