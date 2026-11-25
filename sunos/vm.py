"""Install and run SunOS 4.1.4 in qemu-system-sparc, through its console.

  vm.py install DIR     install SunOS onto DIR/disk.qcow2 from DIR/cd.iso
  vm.py run DIR CMD...  boot DIR/disk.qcow2, run each shell command as root,
                        print its output, and halt; fails at the first
                        command that fails

DIR also holds prom.bin, the SPARCstation 5 OpenBoot PROM (QEMU's own
firmware cannot boot SunOS 4), and for run, xfer.img, a disk that SunOS
sees as /dev/rsd1a (see xfer.py). QEMU is $QEMU or qemu-system-sparc.

QEMU runs in a tmux pane, so that waits can match the screen that SunOS's
full-screen installer draws as well as the console output.
"""
import os
import subprocess
import sys
import time

QEMU = os.environ.get('QEMU', 'qemu-system-sparc')
TMUX = ['tmux', '-L', 'sunos-vm']


def tmux(*args):
    return subprocess.run([*TMUX, *args], check=True, capture_output=True, text=True).stdout


class VM:
    def __init__(self, dir, xfer):
        self.log = os.path.join(dir, 'console.log')
        self.mark = 0
        self.t0 = time.time()
        open(self.log, 'w').close()
        # The disk is SCSI target 3 (sd0) and the CD target 6, as on a real
        # SPARCstation; SunOS expects 512-byte CD blocks.
        cmd = [QEMU, '-M', 'SS-5', '-m', '128', '-bios', f'{dir}/prom.bin', '-nographic',
               '-drive', f'file={dir}/disk.qcow2,format=qcow2,if=scsi,bus=0,unit=3,media=disk',
               '-device', 'scsi-cd,channel=0,scsi-id=6,id=cdrom,drive=cdrom,physical_block_size=512',
               '-drive', f'file={dir}/cd.iso,format=raw,if=none,id=cdrom,media=cdrom,readonly=on']
        # Target 1 is sd1. The installer asks which disk to use unless the
        # system disk is alone.
        if xfer:
            cmd += ['-drive', f'file={dir}/xfer.img,format=raw,if=scsi,bus=0,unit=1,media=disk']
        subprocess.run([*TMUX, 'kill-server'], capture_output=True)
        tmux('new-session', '-d', '-x', '80', '-y', '24', '-s', 'vm', ' '.join(cmd))
        tmux('pipe-pane', '-t', 'vm', f'cat >> {self.log}')

    def output(self, start=0):
        with open(self.log, 'rb') as f:
            return f.read()[start:].decode('latin-1')

    def wait(self, text, timeout=600):
        """Wait until text appears in the console output since the last key
        sent, or on the screen."""
        t0 = time.time()
        while time.time() - t0 < timeout:
            if text in self.output(self.mark) or text in tmux('capture-pane', '-p', '-t', 'vm'):
                print(f'[{time.time() - self.t0:5.0f}s] {text!r}', file=sys.stderr, flush=True)
                return
            time.sleep(2)
        sys.stderr.write(tmux('capture-pane', '-p', '-t', 'vm'))
        sys.exit(f'timed out waiting for {text!r}')

    def keys(self, *keys):
        self.mark = os.path.getsize(self.log)
        tmux('send-keys', '-t', 'vm', *keys)
        time.sleep(1)

    def line(self, text):
        self.mark = os.path.getsize(self.log)
        tmux('send-keys', '-t', 'vm', '-l', text)
        tmux('send-keys', '-t', 'vm', 'Enter')
        time.sleep(1)

    def boot(self, device):
        # The PROM tries the network first and stops at its ok prompt.
        self.wait('ok ', 300)
        self.line(f'boot {device}')

    def halt(self):
        self.line('sync; sync; halt')
        self.wait('Program terminated', 600)
        subprocess.run([*TMUX, 'kill-server'], capture_output=True)


def install(dir):
    vm = VM(dir, xfer=False)
    vm.boot('cdrom')
    vm.wait('exit to single user shell')
    vm.line('1')                         # install the mini-root
    vm.wait('run format')
    vm.line('1')                         # format and label the disk
    vm.wait('format>')
    vm.line('type')
    vm.wait('Specify disk type')
    vm.line('13')                        # SUN2.1G
    vm.wait('format>')
    vm.line('label')
    vm.wait('continue?')
    vm.line('y')
    time.sleep(3)
    vm.line('quit')
    vm.wait('Mini-root installation complete', 900)
    vm.wait('reboot using the just-installed miniroot')
    vm.line('1')
    vm.wait('# ', 600)
    time.sleep(5)
    vm.line('suninstall')
    vm.wait('Your choice', 300)
    vm.line('1')                         # Quick installation
    vm.wait('Others')
    time.sleep(2)
    vm.line('4')                         # another terminal type
    vm.wait('terminal type')
    vm.line('vt100')
    vm.wait('preserve', 300)
    vm.keys('Enter')                     # n, the default
    vm.wait('Full_install', 300)
    vm.keys('Space')                     # down to Full_install, for cc
    vm.keys('Space')
    vm.keys('x')
    vm.wait('Start the installation', 300)
    vm.keys('Enter')                     # y, the default
    vm.wait('Reboot now', 3600)
    vm.keys('Enter')
    vm.boot('disk')
    vm.wait('INSTALLATION MESSAGES', 900)
    vm.line('2')                         # enter the configuration by hand
    vm.wait('RETURN to begin')
    vm.keys('Enter')
    vm.wait('Hostname')
    vm.line('sunbox')
    time.sleep(5)
    for _ in range(7):                   # down to Greenwich Mean Time
        vm.keys('Space')
    vm.keys('x')
    time.sleep(5)
    vm.keys('x')                         # GMT
    vm.wait('system time', 300)
    vm.line('1')                         # keep the clock
    vm.wait('NETWORK', 300)
    vm.line('2')                         # not on a network
    vm.wait('Accept the information', 300)
    vm.keys('y')
    vm.keys('Enter')
    vm.wait('SUPERUSER', 300)
    vm.keys('Enter')                     # no root password
    vm.wait('user account', 300)
    vm.keys('n')
    vm.keys('Enter')
    vm.wait('login:', 900)
    vm.line('root')
    time.sleep(5)
    vm.halt()


def run(dir, commands):
    vm = VM(dir, xfer=True)
    vm.boot('disk')
    vm.wait('login:', 900)
    vm.line('root')
    time.sleep(5)
    vm.line('exec /bin/sh')
    for i, command in enumerate(commands):
        start = os.path.getsize(vm.log)
        # The quotes keep the shell's echo of the command from matching.
        vm.line(f'{command}; echo "DO""NE{i}=$?"')
        vm.wait(f'DONE{i}=', 7200)
        time.sleep(1)
        out = vm.output(start).replace('\r', '')
        sys.stdout.write(out)
        sys.stdout.flush()
        if f'DONE{i}=0' not in out:
            vm.halt()
            sys.exit(f'failed: {command}')
    vm.halt()


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == 'install':
        install(sys.argv[2])
    elif len(sys.argv) > 3 and sys.argv[1] == 'run':
        run(sys.argv[2], sys.argv[3:])
    else:
        sys.exit(__doc__)
