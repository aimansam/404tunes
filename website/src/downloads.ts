// The file names never change between releases, so these links always give the newest version.
const latest = 'https://github.com/aimansam/404tunes/releases/latest/download/';

export const repo = 'https://github.com/aimansam/404tunes';

export const downloads = [
  {
    id: 'android',
    name: 'Android',
    file: latest + 'app-arm64-v8a-release.apk',
    kind: 'APK, 66 MB',
    needs: 'Android 7 or newer. Fits almost every phone made since 2017.',
    steps: [
      'Open the downloaded file. Android asks you to allow installs from your browser: allow it.',
      'Tap Install. Later versions install from inside the app.',
    ],
    more: [
      { name: 'Old 32-bit phones', file: latest + 'app-armeabi-v7a-release.apk' },
      { name: 'Emulators (x86_64)', file: latest + 'app-x86_64-release.apk' },
    ],
  },
  {
    id: 'windows',
    name: 'Windows',
    file: latest + '404tunes-windows-x64-setup.exe',
    kind: 'Installer, 42 MB',
    needs: '64-bit Windows. No admin rights needed.',
    steps: [
      'Run the installer. Windows may say it protected your PC, because the app isn’t code-signed.',
      'Choose More info, then Run anyway. Later versions install from inside the app.',
    ],
    more: [{ name: 'Portable zip', file: latest + '404tunes-windows-x64.zip' }],
  },
  {
    id: 'macos',
    name: 'macOS',
    file: latest + '404tunes-macos-arm64.zip',
    kind: 'Zip, 69 MB',
    needs: 'Macs with Apple silicon (M1 or newer).',
    steps: [
      'Unzip it and open the app once. macOS blocks it, because the app isn’t signed.',
      'Go to System Settings, Privacy & Security, and choose Open Anyway.',
    ],
    more: [],
  },
  {
    id: 'linux',
    name: 'Linux',
    file: latest + '404tunes-linux-x64.tar.gz',
    kind: 'tar.gz, 54 MB',
    needs: '64-bit, with libmpv installed.',
    steps: ['Install libmpv. On Debian and Ubuntu: sudo apt install libmpv2', 'Unpack the file and run bundle/tunes404.'],
    more: [],
  },
];
