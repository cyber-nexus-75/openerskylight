#!/usr/bin/env python3
"""Patch Debian installer boot configs to auto-load a preseed file.

Reads a config file, finds kernel/append lines, and ensures they have:
  auto=true priority=critical file=/cdrom/preseed.cfg

Only adds arguments that are not already present on the line.
"""

import re
import sys

PRESEED_FILE = "file=/cdrom/preseed.cfg"
AUTO = "auto=true"
PRIORITY = "priority=critical"


def patch_line(line: str, is_grub: bool) -> str:
    """Patch a single boot config line if it's a kernel/append line."""
    # Match GRUB 'linux' lines or ISOLINUX 'append' lines
    if is_grub:
        pattern = r'^(\s*linux\s+/install\.amd/vmlinuz\s+)(.*)$'
    else:
        pattern = r'^(\s*append\s+)(.*)$'

    m = re.match(pattern, line)
    if not m:
        return line

    prefix = m.group(1)
    rest = m.group(2)

    # Split off the '---' separator and anything after it
    if ' ---' in rest:
        kernel_args, separator = rest.split(' ---', 1)
        separator = ' ---' + separator
    else:
        kernel_args = rest
        separator = ''

    # Determine which args are missing
    additions = []
    if AUTO not in kernel_args:
        additions.append(AUTO)
    if PRIORITY not in kernel_args:
        additions.append(PRIORITY)
    if PRESEED_FILE not in kernel_args:
        additions.append(PRESEED_FILE)

    if additions:
        kernel_args = kernel_args.rstrip() + ' ' + ' '.join(additions)

    return prefix + kernel_args + separator


def main():
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <config-file> <grub|isolinux>", file=sys.stderr)
        sys.exit(1)

    filepath = sys.argv[1]
    config_type = sys.argv[2]
    is_grub = config_type == 'grub'

    with open(filepath, 'r') as f:
        lines = f.readlines()

    patched = [patch_line(line.rstrip('\n'), is_grub) for line in lines]

    with open(filepath, 'w') as f:
        for line in patched:
            f.write(line + '\n')

    # Report what changed
    changes = sum(1 for orig, new in zip(lines, patched) if orig.rstrip('\n') != new)
    print(f"  Patched {changes} lines in {filepath}")


if __name__ == '__main__':
    main()
