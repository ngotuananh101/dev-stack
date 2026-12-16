import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:dev_stack/features/tunnels/data/tunnel_binaries_adapter.dart';
import 'package:dev_stack/features/tunnels/data/tunnel_downloader_service.dart';
import '../support/tunnel_fakes.dart';

/// A [HttpClientAdapter] whose response never completes on its own: the
/// request only resolves once the caller cancels the [CancelToken] passed to
/// Dio, at which point it throws a cancellation [DioException]. This lets the
/// test observe that `downloadBinary` honours a cancel token without touching
/// the network.
class _CancelAwareAdapter implements HttpClientAdapter {
  final Completer<void> started = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!started.isCompleted) started.complete();

    final cancelled = Completer<void>();
    cancelFuture?.then((_) {
      if (!cancelled.isCompleted) cancelled.complete();
    });
    await cancelled.future;

    throw DioException(requestOptions: options, type: DioExceptionType.cancel);
  }

  @override
  void close({bool force = false}) {}
}

class _BytesAdapter implements HttpClientAdapter {
  _BytesAdapter(this.bytes);

  final List<int> bytes;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;
  late TunnelDownloaderService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tunnel_downloader_test_');
    service = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => true,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('reports binary not downloaded initially', () async {
    final downloaded = await service.isBinaryDownloaded('cloudflare');
    expect(downloaded, isFalse);
  });

  test('resolves binary path inside tunnels folder', () {
    final path = service.getBinaryPath('cloudflare');
    expect(path, contains('tunnels'));
    expect(path, endsWith('cloudflared.exe'));
  });

  test('reports binary downloaded when file exists and is non-empty', () async {
    final binPath = service.getBinaryPath('cloudflare');
    final file = File(binPath);
    await file.parent.create(recursive: true);
    await file.writeAsString('mock binary content');

    final downloaded = await service.isBinaryDownloaded('cloudflare');
    expect(downloaded, isTrue);
  });

  test('cancelling the token aborts an in-flight download', () async {
    final adapter = _CancelAwareAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final token = CancelToken();

    final future = service.downloadBinary(
      'cloudflare',
      dio: dio,
      cancelToken: token,
    );

    await adapter.started.future;
    token.cancel();

    await expectLater(
      future,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
  });

  test('a cancelled download leaves no temp file behind', () async {
    final adapter = _CancelAwareAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final token = CancelToken();

    final future = service.downloadBinary(
      'cloudflare',
      dio: dio,
      cancelToken: token,
    );

    await adapter.started.future;
    token.cancel();
    await future.catchError((_) {});

    expect(tempEntries(service), isEmpty);
  });

  test('the cancellation port cancels the concrete download request', () async {
    final adapter = _CancelAwareAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final concrete = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => true,
      dio: dio,
    );
    final binaries = TunnelBinariesAdapter(concrete);
    final cancellation = FakeTunnelCancellation();

    final future = binaries.downloadBinary(
      'cloudflare',
      cancellation: cancellation,
    );

    await adapter.started.future;
    cancellation.cancel('stop');

    await expectLater(
      future,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(tempEntries(concrete), isEmpty);
  });

  test('downloads a direct executable and reports total progress', () async {
    final dio = Dio()..httpClientAdapter = _BytesAdapter(const [1, 2, 3]);
    final downloader = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => true,
      dio: dio,
    );
    final progress = <double>[];

    await downloader.downloadBinary(
      'cloudflare',
      dio: dio,
      onProgress: progress.add,
    );

    final target = File(downloader.getBinaryPath('cloudflare'));
    expect(await target.readAsBytes(), [1, 2, 3]);
    expect(progress, [1.0]);
    expect(tempEntries(downloader), isEmpty);
  });

  test('an empty direct response does not replace a working binary', () async {
    final target = File(service.getBinaryPath('cloudflare'));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(const [9]);
    final dio = Dio()..httpClientAdapter = _BytesAdapter(const []);

    await expectLater(
      service.downloadBinary('cloudflare', dio: dio),
      throwsA(isA<StateError>()),
    );

    expect(await target.readAsBytes(), [9]);
    expect(tempEntries(service), isEmpty);
  });

  test('extracts a ZIP archive and removes the download temp file', () async {
    final content = List<int>.generate(4, (index) => index + 1);
    final archive = Archive()
      ..addFile(ArchiveFile('ngrok.exe', content.length, content));
    final bytes = ZipEncoder().encode(archive);
    final dio = Dio()..httpClientAdapter = _BytesAdapter(bytes);
    final downloader = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => true,
      dio: dio,
    );

    await downloader.downloadBinary('ngrok', dio: dio);

    final target = File(downloader.getBinaryPath('ngrok'));
    expect(await target.readAsBytes(), content);
    expect(tempEntries(downloader), isEmpty);
  });

  test('a missing archive entry leaves the existing binary untouched', () async {
    final target = File(service.getBinaryPath('ngrok'));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(const [9]);

    final archive = Archive()
      ..addFile(ArchiveFile('README.txt', 3, [1, 2, 3]));
    final bytes = ZipEncoder().encode(archive);
    final dio = Dio()..httpClientAdapter = _BytesAdapter(bytes);

    await expectLater(
      service.downloadBinary('ngrok', dio: dio),
      throwsA(isA<StateError>()),
    );

    expect(await target.readAsBytes(), [9]);
    expect(tempEntries(service), isEmpty);
  });

  test('a failed permission step leaves the previous executable in place', () async {
    final dio = Dio()..httpClientAdapter = _BytesAdapter(const [1, 2, 3]);
    final downloader = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => false,
      dio: dio,
      runProcess: (executable, arguments) async =>
          ProcessResult(0, 1, '', 'permission denied'),
    );
    final target = File(downloader.getBinaryPath('cloudflare'));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(const [9]);

    await expectLater(
      downloader.downloadBinary('cloudflare', dio: dio),
      throwsA(isA<ProcessException>()),
    );

    expect(await target.readAsBytes(), [9]);
    expect(tempEntries(downloader), isEmpty);
  });

  test('overlapping provider downloads do not delete each other temp files', () async {
    final adapter = _BlockingBytesAdapter(const [1, 2, 3]);
    final dio = Dio()..httpClientAdapter = adapter;
    final downloader = TunnelDownloaderService(
      baseDirResolver: () => tempDir.path,
      isWindowsResolver: () => true,
      dio: dio,
    );

    final first = downloader.downloadBinary('cloudflare');
    await _waitForAdapterStart(adapter, 0);
    await waitForTempEntryCount(downloader, 1);

    final second = downloader.downloadBinary('cloudflare');
    await _waitForAdapterStart(adapter, 1);
    // The old shared temp path cannot represent two in-flight requests; give
    // both implementations a chance to create their request-owned files.
    await waitForTempEntryCount(downloader, 2).timeout(
      const Duration(milliseconds: 600),
      onTimeout: () {},
    );

    try {
      adapter.release[0].complete();
      await first;

      expect(tempEntries(downloader), hasLength(1));
      final target = File(downloader.getBinaryPath('cloudflare'));
      expect(await target.readAsBytes(), [1, 2, 3]);
    } finally {
      adapter.release[1].complete();
      await second.catchError((_) {});
    }

    expect(tempEntries(downloader), isEmpty);
  });
}

List<FileSystemEntity> tempEntries(TunnelDownloaderService service) {
  final dir = Directory(service.tunnelsDir);
  if (!dir.existsSync()) return const [];
  return dir
      .listSync()
      .where((entry) => p.basename(entry.path).contains('.download'))
      .toList();
}

Future<void> _waitForAdapterStart(
  _BlockingBytesAdapter adapter,
  int index,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (adapter.started.length <= index) {
    if (!DateTime.now().isBefore(deadline)) {
      fail('download request $index did not start');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  await adapter.started[index].future;
}

Future<void> waitForTempEntryCount(
  TunnelDownloaderService service,
  int count,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (tempEntries(service).length < count) {
    if (!DateTime.now().isBefore(deadline)) {
      expect(tempEntries(service), hasLength(count));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _BlockingBytesAdapter implements HttpClientAdapter {
  _BlockingBytesAdapter(this.bytes);

  final List<int> bytes;
  final List<Completer<void>> started = [];
  final List<Completer<void>> release = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final startedCompleter = Completer<void>();
    final releaseCompleter = Completer<void>();
    started.add(startedCompleter);
    release.add(releaseCompleter);

    final controller = StreamController<Uint8List>();
    unawaited(
      releaseCompleter.future.then((_) {
        controller.add(Uint8List.fromList(bytes));
        controller.close();
      }),
    );
    startedCompleter.complete();

    return ResponseBody(
      controller.stream,
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
