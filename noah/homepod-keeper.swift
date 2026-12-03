// Keeps the HomePod (its AirBeam device) as the Mac's default output, and keeps
// the stream to it healthy. CoreAudio tells us when devices or the default
// output change, so it reacts at once and nothing is forked.
//
// Routing: output goes back to the HomePod when its device appears (login,
// coreaudiod restart, HomePod back on Wi-Fi) or when macOS jumps to a built-in
// or display output that itself just appeared (the monitor waking). An output
// picked by hand is left alone, as are AirPods and anything else that isn't a
// built-in or display output. Pause: touch ~/.homepod-default-pause
//
// Keepalive: a silent stream is held open on the HomePod device. macOS hosts
// audio driver plug-ins in an "adaptive" daemon that drops to background
// priority (coalesced timers, background sockets) whenever no app is playing.
// AirBeam's sender lives there and then runs up to seconds late, so sounds
// start rough and the HomePod keeps asking for packets again. An open stream
// keeps the driver in the foreground band. Silence never makes AirBeam
// reconnect, so this doesn't take the HomePod back from a phone.
import CoreAudio
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let systemObject = AudioObjectID(kAudioObjectSystemObject)
let pauseFile = NSHomeDirectory() + "/.homepod-default-pause"
// Outputs macOS falls back to on its own.
let fallbackTransports: Set<UInt32> = [
  kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeHDMI,
  kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt,
]
// How long after showing up a device counts as "just appeared".
let justAppeared: TimeInterval = 10

func log(_ message: String) {
  let stamp = DateFormatter()
  stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
  print("\(stamp.string(from: Date())) \(message)")
}

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
  var addr = address(selector)
  var value: UInt32 = 0
  var size = UInt32(MemoryLayout<UInt32>.size)
  return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : 0
}

func allDevices() -> [AudioDeviceID] {
  var addr = address(kAudioHardwarePropertyDevices)
  var size: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr else { return [] }
  var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
  guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &ids) == noErr else { return [] }
  return ids
}

func name(_ device: AudioDeviceID) -> String {
  var addr = address(kAudioObjectPropertyName)
  var value: Unmanaged<CFString>?
  var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
  guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr, let value else { return "device \(device)" }
  return value.takeRetainedValue() as String
}

func hasOutput(_ device: AudioDeviceID) -> Bool {
  var addr = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
  var size: UInt32 = 0
  return AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr && size > 0
}

func setDefault(_ selector: AudioObjectPropertySelector, _ device: AudioDeviceID) -> Bool {
  var addr = address(selector)
  var device = device
  return AudioObjectSetPropertyData(systemObject, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device) == noErr
}

// Everything below runs on this queue.
let queue = DispatchQueue(label: "homepod-keeper")
var seen: [AudioDeviceID: (name: String, since: Date)] = [:]
var lastDefault: AudioDeviceID = 0
var keepalive: (device: AudioDeviceID, proc: AudioDeviceIOProcID)?

func holdOpen(_ homepod: AudioDeviceID?) {
  if let held = keepalive {
    if held.device == homepod, read(held.device, kAudioDevicePropertyDeviceIsRunning) != 0 { return }
    AudioDeviceStop(held.device, held.proc)
    AudioDeviceDestroyIOProcID(held.device, held.proc)
    keepalive = nil
  }
  guard let homepod else { return }
  var proc: AudioDeviceIOProcID?
  let created = AudioDeviceCreateIOProcIDWithBlock(&proc, homepod, nil) { _, _, _, output, _ in
    for buffer in UnsafeMutableAudioBufferListPointer(output) {
      if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
    }
  }
  guard created == noErr, let proc else { return log("keepalive: could not open \(name(homepod)) (\(created))") }
  let started = AudioDeviceStart(homepod, proc)
  guard started == noErr else {
    AudioDeviceDestroyIOProcID(homepod, proc)
    return log("keepalive: could not start on \(name(homepod)) (\(started))")
  }
  keepalive = (homepod, proc)
  log("keepalive: holding \(name(homepod)) open")
}

func sync() {
  let now = Date()
  let devices = allDevices()
  for device in devices where seen[device] == nil {
    seen[device] = (name(device), now)
    log("appeared: \(seen[device]!.name)")
  }
  for (device, info) in seen where !devices.contains(device) {
    seen[device] = nil
    log("gone: \(info.name)")
  }

  let homepod = devices.first { seen[$0]!.name.hasSuffix(" (HomePod)") && hasOutput($0) }
  holdOpen(homepod)

  let current = read(systemObject, kAudioHardwarePropertyDefaultOutputDevice)
  let currentName = current == 0 ? "none" : seen[current]?.name ?? name(current)
  if current != lastDefault {
    log("default output: \(currentName)")
    lastDefault = current
  }
  guard let homepod, current != homepod, !FileManager.default.fileExists(atPath: pauseFile),
        fallbackTransports.contains(read(current, kAudioDevicePropertyTransportType))
  else { return }
  let fresh = { (device: AudioDeviceID) in now.timeIntervalSince(seen[device]?.since ?? now) < justAppeared }
  guard fresh(homepod) || fresh(current) else { return }
  if setDefault(kAudioHardwarePropertyDefaultOutputDevice, homepod) {
    _ = setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, homepod)
    log("switched \(currentName) -> \(seen[homepod]!.name)")
  } else {
    log("could not switch to \(seen[homepod]!.name)")
  }
}

let onChange: AudioObjectPropertyListenerBlock = { _, _ in sync() }
// A restarted coreaudiod forgets our listeners and stream, and hands out new
// device IDs, so start over.
let onRestart: AudioObjectPropertyListenerBlock = { _, _ in
  log("coreaudiod restarted")
  seen.removeAll()
  keepalive = nil
  listen()
  sync()
}

func listen() {
  for (selector, block) in [(kAudioHardwarePropertyDevices, onChange),
                            (kAudioHardwarePropertyDefaultOutputDevice, onChange),
                            (kAudioHardwarePropertyServiceRestarted, onRestart)] {
    var addr = address(selector)
    AudioObjectRemovePropertyListenerBlock(systemObject, &addr, queue, block)
    AudioObjectAddPropertyListenerBlock(systemObject, &addr, queue, block)
  }
}

queue.async { listen() }
// A light periodic check as well: it restarts the keepalive if that ever
// stops, and picks up a device whose streams weren't ready at its first event.
let timer = DispatchSource.makeTimerSource(queue: queue)
timer.schedule(deadline: .now(), repeating: 5)
timer.setEventHandler { sync() }
timer.resume()
dispatchMain()
