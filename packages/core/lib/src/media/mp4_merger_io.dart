import 'dart:io';
import 'dart:typed_data';

import 'mp4_merger.dart';

/// The file-backed half of the merge lane, kept out of `mp4_merger.dart` so the
/// planner stays buildable where dart:io is not: Web, and any consumer that only
/// needs to read source files through a [SampleStore].

/// Forward-only output over an open product file.
class FileMergeSink implements MergeSink {
  final RandomAccessFile file;
  FileMergeSink(this.file);
  @override
  void write(Uint8List bytes) => file.writeFromSync(bytes, 0, bytes.length);
}

/// The same writes, plus the cut, seek and flush an in-place append needs.
class FileAppendTarget extends FileMergeSink implements MergeAppendTarget {
  FileAppendTarget(super.file);
  @override
  void truncate(int length) => file.truncateSync(length);
  @override
  void seek(int position) => file.setPositionSync(position);
  @override
  void flush() => file.flushSync();
}
