// What keeps Windows from sleeping through a recording, and wakes it for one. See power.dart.
// Elsewhere nothing yet: Android has its own service (RecordingService.kt), and Linux and macOS
// sleep only when told to, by default.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

const _systemRequired = 1, _simpleText = 1; // PowerRequestSystemRequired, POWER_REQUEST_CONTEXT_SIMPLE_STRING

/// REASON_CONTEXT, with a plain text for a reason.
final class _Reason extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int flags;
  external Pointer<Uint16> text;
  external Pointer<Void> more, reasons; // the rest of its union, not used
}

typedef _CreateRequestC = IntPtr Function(Pointer<_Reason> reason);
typedef _CreateRequestDart = int Function(Pointer<_Reason> reason);
typedef _RequestC = Int32 Function(IntPtr request, Int32 type);
typedef _RequestDart = int Function(int request, int type);
typedef _CreateTimerC = IntPtr Function(Pointer<Void> attributes, Int32 manualReset, Pointer<Void> name);
typedef _CreateTimerDart = int Function(Pointer<Void> attributes, int manualReset, Pointer<Void> name);
typedef _SetTimerC = Int32 Function(
  IntPtr timer,
  Pointer<Int64> due,
  Int32 period,
  Pointer<Void> routine,
  Pointer<Void> arg,
  Int32 resume,
);
typedef _SetTimerDart = int Function(
  int timer,
  Pointer<Int64> due,
  int period,
  Pointer<Void> routine,
  Pointer<Void> arg,
  int resume,
);
typedef _CancelTimerC = Int32 Function(IntPtr timer);
typedef _CancelTimerDart = int Function(int timer);
typedef _LocalAllocC = Pointer<Void> Function(Uint32 flags, IntPtr bytes);
typedef _LocalAllocDart = Pointer<Void> Function(int flags, int bytes);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void> memory);

DynamicLibrary? _kernel;
DynamicLibrary get _k32 => _kernel ??= DynamicLibrary.open('kernel32.dll');
var _awake = false;
int _request = 0; // what asks to stay awake, made once and kept for the app's life
int _timer = 0; // the wake-up timer, made once and kept for the app's life

/// Keeps the computer from sleeping while [on], as players do while they play: a recording goes on
/// with nobody at the keyboard. The screen may still go off. With a power request of its own, not
/// SetThreadExecutionState: that is one state for the app, which a player's or a cast's wakelock
/// sets too, so a film paused let the computer sleep through a recording, and the other way round.
void keepSystemAwake(bool on) {
  if (!Platform.isWindows || _awake == on) return;
  try {
    if (_request == 0) _request = _newRequest();
    if (_request == 0) return;
    final set = _k32.lookupFunction<_RequestC, _RequestDart>(on ? 'PowerSetRequest' : 'PowerClearRequest');
    if (set(_request, _systemRequired) != 0) _awake = on;
  } on Object catch (e) {
    debugPrint('power: $e');
  }
}

/// A power request, asking for nothing yet; 0 when Windows makes none.
int _newRequest() {
  const why = 'Capy TV is recording';
  final create = _k32.lookupFunction<_CreateRequestC, _CreateRequestDart>('PowerCreateRequest');
  final alloc = _k32.lookupFunction<_LocalAllocC, _LocalAllocDart>('LocalAlloc');
  final release = _k32.lookupFunction<_LocalFreeC, _LocalFreeC>('LocalFree');
  final text = alloc(0x40, 2 * (why.length + 1)).cast<Uint16>(); // zeros, so it ends in one
  final reason = alloc(0x40, sizeOf<_Reason>()).cast<_Reason>();
  try {
    if (text == nullptr || reason == nullptr) return 0;
    text.asTypedList(why.length).setAll(0, why.codeUnits);
    reason.ref
      ..flags = _simpleText
      ..text = text;
    final request = create(reason);
    return request == -1 ? 0 : request; // INVALID_HANDLE_VALUE
  } finally {
    release(reason.cast());
    release(text.cast());
  }
}

/// Wakes the computer from sleep at [at], for a recording that starts then (a waitable timer that
/// resumes the system, where its power plan allows wake timers, as it does by default plugged in);
/// null: no wake-up.
void wakeSystemAt(DateTime? at) {
  if (!Platform.isWindows) return;
  try {
    if (at == null) {
      if (_timer != 0) _k32.lookupFunction<_CancelTimerC, _CancelTimerDart>('CancelWaitableTimer')(_timer);
      return;
    }
    if (_timer == 0) {
      final create = _k32.lookupFunction<_CreateTimerC, _CreateTimerDart>('CreateWaitableTimerW');
      _timer = create(nullptr, 1, nullptr);
      if (_timer == 0) return;
    }
    final alloc = _k32.lookupFunction<_LocalAllocC, _LocalAllocDart>('LocalAlloc');
    final release = _k32.lookupFunction<_LocalFreeC, _LocalFreeC>('LocalFree');
    final set = _k32.lookupFunction<_SetTimerC, _SetTimerDart>('SetWaitableTimer');
    final due = alloc(0x40, 8).cast<Int64>();
    if (due == nullptr) return;
    try {
      // When, as a FILETIME: tenths of a microsecond since 1601, in UTC
      due.value = at.toUtc().microsecondsSinceEpoch * 10 + 116444736000000000;
      set(_timer, due, 0, nullptr, nullptr, 1);
    } finally {
      release(due.cast());
    }
  } on Object catch (e) {
    debugPrint('power: $e');
  }
}
