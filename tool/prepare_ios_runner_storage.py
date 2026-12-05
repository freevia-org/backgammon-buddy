"""Allocate and remove only this iOS job's private external-volume scratch."""
import argparse
import os
from pathlib import Path
import shutil
import tempfile

PREFIX = 'backgammon-buddy-ios-'
OUTPUTS = (('app/build', 'app-build'), ('native/gnubg/build', 'gnubg-build'))


def remove_private_tree(root):
    # Only caller-created job roots are passed here. Never follow symlinks.
    for folder, _, _ in os.walk(root, followlinks=False):
        path = Path(folder)
        path.chmod(path.stat().st_mode | 0o700)
    shutil.rmtree(root)


def scratch_parent(mount, require_mounted=True):
    if (mount.is_symlink() or not mount.is_dir() or
            (require_mounted and (not os.path.ismount(mount) or
                                  mount.stat().st_dev == Path('/').stat().st_dev))):
        raise ValueError(f'Expected a separately mounted volume: {mount}')
    scratch = mount / 'Tmp'
    if scratch.is_symlink():
        raise ValueError(f'Refusing symlinked scratch directory: {scratch}')
    scratch.mkdir(mode=0o700, exist_ok=True)
    if not scratch.is_dir() or scratch.stat().st_dev != mount.stat().st_dev:
        raise ValueError(f'Scratch directory is not on the volume: {scratch}')
    return scratch


def cleanup(workspace, mount, build_temp, require_mounted=True):
    scratch = scratch_parent(mount, require_mounted)
    root = build_temp.parent
    if (build_temp.name != 'temp' or root.parent != scratch or
            not root.name.startswith(PREFIX) or root.is_symlink()):
        raise ValueError(f'Refusing to remove unrecognized job storage: {build_temp}')
    if not root.exists():
        return
    if not root.is_dir():
        raise ValueError(f'Job storage is not a directory: {root}')
    links = [(workspace / link, root / target) for link, target in OUTPUTS]
    # Check every path before removing anything. Never unlink another job's
    # output or follow a replaced link into a shared cache.
    for link, expected in links:
        if link.is_symlink() and link.resolve() != expected.resolve():
            raise ValueError(f'Refusing to remove another job output link: {link}')
        if link.exists() and not link.is_symlink():
            raise ValueError(f'Refusing to remove a non-symlink output: {link}')
    for link, _ in links:
        if link.is_symlink():
            link.unlink()

    # Some package directories in this job's own scratch are read-only.
    remove_private_tree(root)


def prepare(workspace, mount, require_mounted=True, minimum_free=50 * 1024**3):
    scratch = scratch_parent(mount, require_mounted)
    if shutil.disk_usage(mount).free < minimum_free:
        raise ValueError(f'Insufficient free space on {mount}')
    outputs = [workspace / link for link, _ in OUTPUTS]
    if any(path.exists() or path.is_symlink() for path in outputs):
        raise ValueError('A build output path already exists; refusing to replace it')
    root = Path(tempfile.mkdtemp(prefix=PREFIX, dir=scratch))
    root.chmod(0o700)
    created_links = []
    try:
        for name in ('temp', 'tmp', 'cargo', 'pub', 'app-build', 'gnubg-build'):
            (root / name).mkdir(mode=0o700)
        for link, target in OUTPUTS:
            path = workspace / link
            path.symlink_to(root / target, target_is_directory=True)
            created_links.append((path, root / target))
    except Exception:
        for path, target in created_links:
            if path.is_symlink() and path.resolve() == target.resolve():
                path.unlink()
        remove_private_tree(root)
        raise
    return {'BGB_BUILD_TEMP': str(root / 'temp'),
            'CARGO_TARGET_DIR': str(root / 'cargo'),
            'PUB_CACHE': str(root / 'pub'), 'TMPDIR': str(root / 'tmp') + '/'}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--workspace', required=True, type=Path)
    parser.add_argument('--mount', required=True, type=Path)
    parser.add_argument('--env-file', type=Path)
    parser.add_argument('--cleanup', type=Path, metavar='BUILD_TEMP')
    args = parser.parse_args()
    if args.cleanup:
        cleanup(args.workspace, args.mount, args.cleanup)
        return
    if not args.env_file:
        parser.error('--env-file is required when preparing storage')
    variables = prepare(args.workspace, args.mount)
    try:
        with args.env_file.open('a') as output:
            for key, value in variables.items():
                output.write(f'{key}={value}\n')
    except Exception:
        cleanup(args.workspace, args.mount, Path(variables['BGB_BUILD_TEMP']))
        raise
    print(f"Dedicated private iOS build storage: {Path(variables['BGB_BUILD_TEMP']).parent}")


if __name__ == '__main__':
    main()
