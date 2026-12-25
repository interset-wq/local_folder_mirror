import 'dart:async';

/// Minimal asynchronous mutex that runs actions one at a time in FIFO order.
class SerialLock {
  Future<void> _tail = Future<void>.value();

  Future<T> synchronized<T>(Future<T> Function() action) {
    final gate = Completer<void>();
    final previous = _tail;
    _tail = gate.future;
    return previous.then((_) => action()).whenComplete(gate.complete);
  }
}
