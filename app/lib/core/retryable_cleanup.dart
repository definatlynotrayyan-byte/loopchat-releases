/// Drain all independent resources, retain successful checkpoints, and allow
/// failed cleanup to be retried without reopening an account over old writers.
class RetryableCleanup {
  final _done = <String>{};
  Future<void>? _running;

  Future<void> run(Map<String, Future<void> Function()> tasks) =>
      _running ??= _run(tasks).whenComplete(() => _running = null);

  Future<void> _run(Map<String, Future<void> Function()> tasks) async {
    Object? failure;
    StackTrace? trace;
    await Future.wait(
      tasks.entries.where((t) => !_done.contains(t.key)).map((task) async {
        try {
          await task.value();
          _done.add(task.key);
        } catch (error, stack) {
          failure ??= error;
          trace ??= stack;
        }
      }),
    );
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
  }
}
