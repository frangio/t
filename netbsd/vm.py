"""Install and run NetBSD/sparc in qemu-system-sparc, through its console.

  vm.py install DIR     install NetBSD onto DIR/disk.qcow2 from DIR/cd.iso,
                        running install.sh from the tar file on DIR/xfer.img
  vm.py run DIR CMD...  boot DIR/disk.qcow2, run each shell command as root,
                        print its output, and power off; fails at the first
                        command that fails

DIR/xfer.img is a disk that NetBSD sees as /dev/rsd1a (see sunos/xfer.py:
NetBSD/sparc reads Sun disk labels). QEMU's own firmware, OpenBIOS, boots
NetBSD. QEMU is $QEMU or qemu-system-sparc.

QEMU runs in a tmux pane, so that waits can match the console output. The
VM is powered off with halt -p, which syncs the disks first and then makes
QEMU exit; killing QEMU before the sync loses recent writes.
"""
import os
import subprocess
import sys
import time

QEMU = os.environ.get('QEMU', 'qemu-system-sparc')
TMUX = ['tmux', '-L', 'netbsd-vm']


def tmux(*args):
    return subprocess.run([*TMUX, *args], check=True, capture_output=True, text=True).stdout


class VM:
    def __init__(self, dir, cd):
        self.log = os.path.join(dir, 'console.log')
        self.mark = 0
        self.t0 = time.time()
        open(self.log, 'w').close()
        # The disk is SCSI target 0 (sd0), the transfer disk target 1 (sd1)
        # and the CD target 2 (cd0).
        cmd = [QEMU, '-M', 'SS-5', '-m', '256', '-nographic',
               '-drive', f'file={dir}/disk.qcow2,format=qcow2,if=scsi,bus=0,unit=0',
               '-drive', f'file={dir}/xfer.img,format=raw,if=scsi,bus=0,unit=1']
        if cd:
            cmd += ['-drive', f'file={dir}/cd.iso,format=raw,if=scsi,bus=0,unit=2,media=cdrom,readonly=on',
                    '-boot', 'd']
        subprocess.run([*TMUX, 'kill-server'], capture_output=True)
        tmux('new-session', '-d', '-x', '200', '-y', '50', '-s', 'vm', ' '.join(cmd))
        tmux('pipe-pane', '-t', 'vm', f'cat >> {self.log}')

    def output(self, start=0):
        with open(self.log, 'rb') as f:
            return f.read()[start:].decode('latin-1')

    def wait(self, text, timeout=600):
        """Wait until text appears in the console output since the last line
        sent."""
        t0 = time.time()
        while time.time() - t0 < timeout:
            if text in self.output(self.mark):
                print(f'[{time.time() - self.t0:5.0f}s] {text!r}', file=sys.stderr, flush=True)
                return
            time.sleep(2)
        sys.stderr.write(self.output()[-3000:])
        sys.exit(f'timed out waiting for {text!r}')

    def line(self, text):
        self.mark = os.path.getsize(self.log)
        tmux('send-keys', '-t', 'vm', '-l', text)
        tmux('send-keys', '-t', 'vm', 'Enter')
        time.sleep(1)

    def command(self, i, command, timeout):
        """Run command in the shell, print its output, and return whether it
        succeeded."""
        start = os.path.getsize(self.log)
        # The quotes keep the shell's echo of the command from matching.
        self.line(f'{command}; echo "DO""NE{i}=$?"')
        self.wait(f'DONE{i}=', timeout)
        time.sleep(1)
        out = self.output(start).replace('\r', '')
        sys.stdout.write(out)
        sys.stdout.flush()
        return f'DONE{i}=0' in out

    def poweroff(self, command='sync; halt -p'):
        self.line(command)
        t0 = time.time()
        while subprocess.run([*TMUX, 'has-session', '-t', 'vm'], capture_output=True).returncode == 0:
            if time.time() - t0 > 600:
                sys.stderr.write(self.output()[-3000:])
                subprocess.run([*TMUX, 'kill-server'], capture_output=True)
                sys.exit('timed out waiting for QEMU to exit')
            time.sleep(2)
        print(f'[{time.time() - self.t0:5.0f}s] powered off', file=sys.stderr, flush=True)


def install(dir):
    vm = VM(dir, cd=True)
    # The CD's kernel loads the rest of the installer from the CD.
    vm.wait('Installation medium to load the additional utilities from:', 600)
    vm.line('1')                         # cdrom
    vm.wait('CD-ROM device to use')
    vm.line('')                          # /dev/cd0a
    vm.wait('Path to instfs.tgz')
    vm.line('')
    vm.wait('Terminal type?', 600)
    vm.line('')                          # vt100
    vm.wait('(S)hell?')
    vm.line('S')
    vm.wait('# ')
    ok = vm.command(0, 'cd /tmp && tar xf /dev/rsd1a install.sh && sh install.sh', 3600)
    # The installer's disk is unmounted (or never mounted) by now.
    vm.poweroff('halt -p')
    if not ok:
        sys.exit('install.sh failed')


def run(dir, commands):
    vm = VM(dir, cd=False)
    vm.wait('login:', 900)
    vm.line('root')
    vm.wait('# ', 300)
    for i, command in enumerate(commands):
        if not vm.command(i, command, 6 * 3600):
            vm.poweroff()
            sys.exit(f'failed: {command}')
    vm.poweroff()


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == 'install':
        install(sys.argv[2])
    elif len(sys.argv) > 3 and sys.argv[1] == 'run':
        run(sys.argv[2], sys.argv[3:])
    else:
        sys.exit(__doc__)
