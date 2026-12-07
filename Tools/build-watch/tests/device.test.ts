import { describe, expect, test } from 'claude-code/testing'

import {
  androidDevices,
  cableInterfaces,
  iosDevices,
  isDeviceLive,
  macAddresses,
  serverLinks,
  serverPorts,
  liveTargets,
  learnIds,
  markerOwner,
  launchedAndroidApp,
  androidPackage,
  adbError,
  withShim,
  shortBranch,
  explainBuildError,
  rawError,
  nextPort,
  targetOf,
  appBundleId,
  isAppFolder,
  launchedApp,
  claudeAncestor,
  isMineServer,
  processTable,
  connectState,
  launchError,
  usbKinds,
  isReleaseCopy,
} from '../hooks/register'

// Read from this Mac on 2026-12-03.
const DEVICECTL = `Name                         Hostname   Identifier                                    State         Model                                              Reality
Work iPhone                            00008120-000A00000000001E (UDID)              connected     iPhone 15 (iPhone15,4)                             physical
iPad                                    00008112-000A00000000002E (UDID)              unavailable   iPad Pro (12.9-inch) (6th generation) (iPad14,5)   physical
iPhone Duo                              00000000-0000-4000-8000-000000000001 (UDID)   connected     iPhone Duo (iPhone19,4)                            simulated
`

describe('device checks', () => {
  test('reads the real phones and tablets from devicectl, not the simulators', async () => {
    expect(iosDevices(DEVICECTL)).toEqual([
      { name: 'Work iPhone', udid: '00008120-000A00000000001E', kind: 'iPhone', isReachable: true },
      { name: 'iPad', udid: '00008112-000A00000000002E', kind: 'iPad', isReachable: false },
    ])
    expect(iosDevices(DEVICECTL.replace('connected  ', 'available (paired)'))[0]?.isReachable).toBe(true)
  })
  test('finds the cable interface for each kind from the device tree', async () => {
    // Read from this Mac on 2026-12-03, iPhone and iPad both plugged in.
    const tree = `+-o Root  <class IORegistryEntry>
          +-o usb-drd0@2280000  <class AppleARMIODevice>
                +-o iPhone@00100000  <class IOUSBHostDevice, id 0x1>
                      +-o en9  <class IOEthernetInterface, id 0x9>
+-o Root  <class IORegistryEntry>
                +-o iPhone@00100000  <class IOUSBHostDevice, id 0x1>
                  +-o NCM Data@4  <class IOUSBHostInterface>
                    +-o AppleUSBNCMData  <class AppleUSBNCMData>
                      +-o en14  <class IOEthernetInterface, id 0x100033b42>
+-o Root  <class IORegistryEntry>
                +-o iPad@01200000  <class IOUSBHostDevice, id 0x2>
                  +-o NCM Data@3  <class IOUSBHostInterface>
                      +-o en17  <class IOEthernetInterface, id 0x100033a4c>
+-o Root  <class IORegistryEntry>
                +-o USB 10/100/1000 LAN@1  <class IOUSBHostDevice>
                      +-o en8  <class IOEthernetInterface, id 0x3>
`
    expect(cableInterfaces(tree)).toEqual({ iPhone: ['en9', 'en14'], iPad: ['en17'] })
    expect(cableInterfaces('')).toEqual({})
  })
  test('reads adb', async () => {
    expect(
      androidDevices('List of devices attached\nR5CT1 device usb:1-1 product:x model:SM_S911B device:y\n192.168.1.5:5555 device\nX offline\n'),
    ).toEqual([
      { serial: 'R5CT1', model: 'SM S911B' },
      { serial: '192.168.1.5:5555', model: '192.168.1.5:5555' },
    ])
  })
  test('a real iPhone reports itself as iPhone to the app server', async () => {
    const targets = liveTargets(
      '[{"deviceName":"iPhone Duo","id":"sim-1"},{"deviceName":"iPhone Duo","id":"sim-2"},' +
        '{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}},' +
        '{"deviceName":"iPhone","id":"abc-2","reactNative":{"logicalDeviceId":"abc"}}]',
    )
    expect(targets).toEqual([
      { name: 'iPhone Duo', id: 'sim' },
      { name: 'iPhone', id: 'abc' },
    ])
    const phone = { name: 'Work iPhone', kind: 'iPhone' as const, udid: 'u1' }
    expect(isDeviceLive(phone, targets)).toBe(true)
    expect(isDeviceLive({ name: 'iPad', kind: 'iPad', udid: 'u2' }, targets)).toBe(false)
    expect(isDeviceLive(phone, [{ name: 'iPhone Duo', id: 'sim' }])).toBe(false)
    expect(isDeviceLive({ name: 'SM S911B', kind: 'Android', udid: 'R5CT1' }, [{ name: 'SM-S911B - 14 - API 34', id: 'x' }])).toBe(true)
    expect(isDeviceLive({ name: 'SM S911B', kind: 'Android', udid: 'R5CT1' }, [{ name: 'Pixel 8 - 15 - API 35', id: 'y' }])).toBe(false)
    expect(liveTargets('not json')).toEqual([])
  })
  test('two iPhones: the ids learned for each tell them apart', async () => {
    const a = { name: 'Work iPhone', kind: 'iPhone' as const, udid: 'u1' }
    const b = { name: 'Test iPhone', kind: 'iPhone' as const, udid: 'u2' }
    const onA = [{ name: 'iPhone', id: 'abc' }]
    // Nothing learned yet: either could be the one.
    expect(isDeviceLive(a, onA)).toBe(true)
    expect(isDeviceLive(b, onA)).toBe(true)
    const known = { u1: ['abc'] }
    expect(isDeviceLive(a, onA, known)).toBe(true)
    expect(isDeviceLive(b, onA, known)).toBe(false)
  })
  test('learns whose an id is from a lone phone, or from a Connect', async () => {
    const ports = new Map([[8082, [{ name: 'iPhone', id: 'abc' }]]])
    // One iPhone paired with the Mac: the iPhone on the server is it.
    expect(learnIds({}, [{ kind: 'iPhone', udid: 'u1' }], ports, [])).toEqual({ u1: ['abc'] })
    // Two: nothing to learn, unless one was just connected and the id is new on that port.
    const two = [{ kind: 'iPhone' as const, udid: 'u1' }, { kind: 'iPhone' as const, udid: 'u2' }]
    const none = {}
    expect(learnIds(none, two, ports, [])).toBe(none)
    expect(learnIds({}, two, ports, [{ udid: 'u2', kind: 'iPhone', port: 8082, before: [] }])).toEqual({ u2: ['abc'] })
    expect(learnIds(none, two, ports, [{ udid: 'u2', kind: 'iPhone', port: 8082, before: ['abc'] }])).toBe(none)
    // An id already someone's stays theirs.
    const known = { u1: ['abc'] }
    expect(learnIds(known, [{ kind: 'iPhone', udid: 'u2' }], ports, [])).toBe(known)
  })
  test('finds the device a build went to', async () => {
    const list = [
      { name: 'Work iPhone', kind: 'iPhone' as const, udid: 'u1', link: 'cable' as const, isLive: true, port: null },
      { name: 'iPad', kind: 'iPad' as const, udid: 'u2', link: 'off' as const, isLive: false, port: null },
    ]
    expect(targetOf({ platform: 'iOS', target: 'Work iPhone' }, list)?.name).toBe('Work iPhone')
    expect(targetOf({ platform: 'iOS', target: '' }, list)?.name).toBe('Work iPhone')
    expect(targetOf({ platform: 'iOS', target: 'Someone else' }, list)).toBe(null)
    expect(targetOf({ platform: 'Android', target: '' }, list)).toBe(null)
  })
})

describe('the cable', () => {
  // Read from this Mac on 2026-12-03, when arp had forgotten the phone (the mod no longer reads arp).
  const IOREG = `          "USB Product Name" = "iPhone"\n  |           "USB Product Name" = "USB 10_100_1000 LAN"\n`

  test('sees a plugged-in iPhone on USB', async () => {
    expect([...usbKinds(IOREG)]).toEqual(['iPhone'])
    expect(usbKinds('"USB Product Name" = "4-Port USB 3.0 Hub"').size).toBe(0)
  })
})

describe('how the phone reaches the app server', () => {
  // Read from this Mac on 2026-12-03.
  const IFCONFIG = `lo0: flags=8049<UP,LOOPBACK> mtu 16384
	inet 127.0.0.1 netmask 0xff000000
	inet6 fe80::1%lo0 prefixlen 64 scopeid 0x1
en0: flags=8863<UP> mtu 1500
	inet6 fe80::1111:2222:3333:4444%en0 prefixlen 64 secured scopeid 0xe
	inet 192.168.1.98 netmask 0xffffff00 broadcast 192.168.1.255
en14: flags=8863<UP> mtu 1500
	inet6 fe80::5555:6666:7777:8888%en14 prefixlen 64 secured scopeid 0x1d
	inet 169.254.34.106 netmask 0xffff0000 broadcast 169.254.255.255
`
  const cable = new Set(['en9', 'en14', 'en15'])
  // Two dead connections on old cable addresses, one on the current one.
  const OLD_CABLE = `node 9465 m 14u IPv6 0x1 0t0 TCP [::1]:8081->[::1]:61534 (ESTABLISHED)
node 9465 m 20u IPv6 0x3 0t0 TCP 169.254.235.187:8081->169.254.12.201:56135 (ESTABLISHED)
node 9465 m 45u IPv6 0x4 0t0 TCP 169.254.92.238:8081->169.254.12.201:56340 (ESTABLISHED)
`
  const CABLE = OLD_CABLE + 'node 9465 m 19u IPv6 0x2 0t0 TCP 169.254.34.106:8081->169.254.12.201:56456 (ESTABLISHED)\n'
  // Configure Bundler set to Example-Mac.local: in on the Wi-Fi's IPv6 link-local address.
  const BY_NAME =
    'node 9465 m 50u IPv6 0x5 0t0 TCP [fe80:e::1111:2222:3333:4444]:8081->[fe80:e::9999:aaaa:bbbb:cccc]:53462 (ESTABLISHED)\n'

  test('a connection on the current cable address is by cable', async () => {
    expect(serverLinks(CABLE, macAddresses(IFCONFIG), cable)).toEqual({ cable: true, wifi: false })
  })
  test('connections on old cable addresses are dead', async () => {
    expect(serverLinks(OLD_CABLE, macAddresses(IFCONFIG), cable)).toEqual({ cable: false, wifi: false })
  })
  test('once the cable is out, its connection is dead', async () => {
    const unplugged = IFCONFIG.replace(/en14:[\s\S]*$/, '')
    expect(serverLinks(CABLE, macAddresses(unplugged), cable)).toEqual({ cable: false, wifi: false })
  })
  test('a second session\'s app server on 8082 counts, others do not', async () => {
    const ON_8082 = BY_NAME.replace(/\]:8081->/, ']:8082->')
    expect(serverLinks(ON_8082, macAddresses(IFCONFIG), cable)).toEqual({ cable: false, wifi: false })
    expect(serverLinks(ON_8082, macAddresses(IFCONFIG), cable, [8081, 8082])).toEqual({ cable: false, wifi: true })
  })
  test('finds every app server from 8081 up', async () => {
    const LISTEN = `node 9465 m 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)
node 7001 m 15u IPv6 0x2 0t0 TCP *:8082 (LISTEN)
node 7002 m 15u IPv4 0x3 0t0 TCP 127.0.0.1:5173 (LISTEN)
ControlCe 500 m 9u IPv4 0x4 0t0 TCP *:8085 (LISTEN)
`
    expect(serverPorts(LISTEN)).toEqual([{ port: 8081, pid: 9465 }, { port: 8082, pid: 7001 }])
  })
  test('the .local name comes in over Wi-Fi on IPv6', async () => {
    expect(serverLinks(BY_NAME, macAddresses(IFCONFIG), cable)).toEqual({ cable: false, wifi: true })
  })
  test('an IPv6 connection whose address the Mac no longer has is dead', async () => {
    const changed = IFCONFIG.replace('fe80::1111:2222:3333:4444', 'fe80::aaaa:bbbb:cccc:dddd')
    expect(serverLinks(BY_NAME, macAddresses(changed), cable)).toEqual({ cable: false, wifi: false })
  })
  test('reads the Mac addresses but loopback', async () => {
    const { byAddress, byScope } = macAddresses(IFCONFIG)
    expect(byAddress.get('192.168.1.98')).toBe('en0')
    expect(byAddress.has('127.0.0.1')).toBe(false)
    expect(byScope.get(14)).toBe('en0')
    expect(byScope.has(1)).toBe(false)
  })
})

describe('connecting the phone to this branch', () => {
  const phone = { name: 'Work iPhone', kind: 'iPhone' as const, udid: 'u1', link: 'wifi' as const, isLive: false, port: null }
  test('live only when it is on this branch\'s server', async () => {
    expect(connectState({ ...phone, isLive: true, port: 8082 }, 8082, undefined, 0)).toBe('live')
    expect(connectState({ ...phone, isLive: true, port: 8081 }, 8082, undefined, 0)).toBe('other')
    expect(connectState(phone, 8082, undefined, 0)).toBe('off')
  })
  test('a Connect waits 30 s for the app, then says it failed', async () => {
    const c = { status: 'connecting' as const, port: 8082, at: 1000, error: null, detail: null }
    expect(connectState(phone, 8082, c, 20_000)).toBe('connecting')
    expect(connectState(phone, 8082, c, 40_000)).toBe('failed')
    expect(connectState({ ...phone, isLive: true, port: 8082 }, 8082, c, 2000)).toBe('live')
    // A Connect to another server does not count for this one.
    expect(connectState(phone, 8081, c, 2000)).toBe('off')
  })
  test('finds the project\'s app among the phone\'s apps by the project\'s name', async () => {
    const apps = '{"apps":[{"bundleIdentifier" : "com.apple.x", "name" : "Maps"},{"bundleIdentifier" : "notesApp", "name" : "Notes"}]}'
    expect(appBundleId(apps, 'notes-app')).toBe('notesApp')
    expect(appBundleId(apps, '@acme/maps')).toBe('com.apple.x')
    expect(appBundleId(apps, 'something-else')).toBe(null)
    expect(appBundleId(apps, '')).toBe(null)
  })
  test('reads the app a build launched', async () => {
    expect(launchedApp('info Installing\ninfo Launching "notesApp"\nsuccess Successfully launched')).toBe('notesApp')
    expect(launchedApp('BUILD SUCCESSFUL')).toBe(null)
  })
  test('says what to do when the launch fails', async () => {
    expect(launchError('ERROR: The device is locked.')).toBe('Your phone is locked. Unlock it, then try again.')
    expect(launchError('ERROR: Device was not found')).toContain("Mac's Wi‑Fi")
  })
  test('Android: reads the app a build started, or finds it by the project\'s name', async () => {
    expect(launchedAndroidApp('Starting: Intent { cmp=com.example.notesapp/.MainActivity }')).toBe('com.example.notesapp')
    expect(launchedAndroidApp('BUILD SUCCESSFUL')).toBe(null)
    const list = 'package:com.android.chrome\npackage:com.example.notesapp\n'
    expect(androidPackage(list, 'notes-app')).toBe('com.example.notesapp')
    expect(androidPackage(list, 'something-else')).toBe(null)
  })
  test('Android: says what to do when adb fails', async () => {
    expect(adbError('error: device unauthorized.')).toContain('USB debugging')
    expect(adbError("error: device 'R5CT1' not found")).toContain('check the cable')
  })
  test("errors in plain words, the tool's own line kept apart", async () => {
    expect(launchError('ERROR: something odd (com.apple.dt.CoreDeviceError error 1.)')).toBe(
      "The app wouldn't start on your phone. Open it by hand, then try again.",
    )
    expect(rawError('\nERROR: something odd (com.apple.dt.CoreDeviceError error 1.)\n')).toBe(
      'ERROR: something odd (com.apple.dt.CoreDeviceError error 1.)',
    )
    expect(rawError('')).toBe(null)
    expect(explainBuildError('error: No profiles for \'notesApp\' were found')).toContain("couldn't sign")
    expect(explainBuildError('AppDelegate.swift:12:3: error: cannot find x')).toContain("native code doesn't compile")
    expect(explainBuildError('[!] The sandbox is not in sync with the Podfile.lock')).toContain('pod install')
    expect(explainBuildError('error: something new')).toBe('The build stopped with an error. Ask Claude to look at it.')
  })
  test('Start it takes the first free port from 8081 to 8099', async () => {
    expect(nextPort([8081, 8082])).toBe(8083)
    expect(nextPort([8082])).toBe(8081)
    expect(nextPort(Array.from({ length: 19 }, (_, i) => 8081 + i))).toBe(null)
  })
  test('finds a build\'s device by its UDID too', async () => {
    const list = [{ name: 'Work iPhone', kind: 'iPhone' as const, udid: 'u1', link: 'wifi' as const, isLive: false, port: null }]
    expect(targetOf({ platform: 'iOS', target: 'u1' }, list)?.name).toBe('Work iPhone')
  })
  test('names a branch by its ticket', async () => {
    expect(shortBranch('APP-42-smaller-fixes')).toBe('APP-42')
    expect(shortBranch('develop')).toBe('develop')
    expect(shortBranch('feature/a-very-long-branch-name-here')).toBe('feature/a-very-long-bra…')
    expect(shortBranch(null)).toBe('this branch')
  })
  test('an iOS build runs with the stand-in ipconfig first on its PATH', async () => {
    expect(withShim('npm run ios:debug -- --port 8082', '/Users/m/.claude/build-watch/bin')).toBe(
      `export PATH='/Users/m/.claude/build-watch/bin':"$PATH"; npm run ios:debug -- --port 8082`,
    )
  })
})

describe('which window an app server belongs to', () => {
  // Read from this Mac on 2026-12-03: two VS Code windows, both started in the main clone.
  const PS = `    1     0 /sbin/launchd
 7001     1 /Applications/Visual Studio Code.app/Contents/MacOS/Code
 7034  7001 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)
 7367  7034 /Users/m/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
39236  7034 /Users/m/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
 9444  7367 /bin/zsh
 9445  9444 npm exec react-native start --reset-cache
 9465  9445 node
40589 39236 /bin/zsh
40590 40589 npm exec react-native start --port 8082 --reset-cache
40618 40590 node
50000     1 node
`
  const table = processTable(PS)
  test('each server is under the window that started it', async () => {
    expect(claudeAncestor(9465, table)).toBe(7367)
    expect(claudeAncestor(40618, table)).toBe(39236)
    expect(claudeAncestor(50000, table)).toBe(null)
  })
  test('a server serves the windows whose folder it runs in', async () => {
    const clone = '/Users/m/notes-app'
    expect(isMineServer(39236, 39236, clone, clone)).toBe(true)
    // Another window's server in this same folder serves this window's code too.
    expect(isMineServer(7367, 39236, clone, clone)).toBe(true)
    expect(isMineServer(7367, 39236, '/Users/m/other', clone)).toBe(false)
    // Started in a terminal: the folder decides.
    expect(isMineServer(null, 39236, clone, clone)).toBe(true)
    expect(isMineServer(null, 39236, '/Users/m/other', clone)).toBe(false)
  })
  test('a server Start it began is the window\'s its note names, while that window is open', async () => {
    // Started by Start it from 39236: npm exec 50010, left running under launchd.
    const started = processTable(`${PS}50010     1 npm exec react-native start --port 8083\n50011 50010 node\n`)
    expect(markerOwner('50010 39236\n', 50011, started)).toBe(39236)
    // Another server on that port later, not under the starter: the old note says nothing.
    expect(markerOwner('50010 39236\n', 50000, started)).toBe(null)
    // The window has closed.
    expect(markerOwner('50010 11111\n', 50011, started)).toBe(null)
    expect(markerOwner(null, 50011, started)).toBe(null)
  })
})

describe('which windows it watches phones in', () => {
  const app = JSON.stringify({ name: 'notes-app', dependencies: { 'react-native': '0.80.0' } })
  test('an app\'s folder: react-native, and an ios or android folder', async () => {
    expect(isAppFolder(app, true)).toBe(true)
  })
  test('not a library, which has react-native but no native folder, nor anything else', async () => {
    expect(isAppFolder(app, false)).toBe(false)
    expect(isAppFolder(JSON.stringify({ peerDependencies: { 'react-native': '*' } }), true)).toBe(false)
    expect(isAppFolder(null, true)).toBe(false)
    expect(isAppFolder('not json', true)).toBe(false)
  })
})

test('a release copy on Android is told apart from a debug build', () => {
  // As the Samsung's release install printed it on 2026-12-03.
  expect(isReleaseCopy('    versionName=3.0.1\n    pkgFlags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]\n')).toBe(true)
  expect(isReleaseCopy('    pkgFlags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]\n')).toBe(false)
  expect(isReleaseCopy('Unable to find package: x')).toBe(false)
})
