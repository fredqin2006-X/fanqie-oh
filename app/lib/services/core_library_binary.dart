import 'dart:typed_data';

enum CoreLibraryFormat { elf, pe, machO }

enum CoreLibraryArchitecture { armv7, arm64, x86_64, other }

enum CoreLibraryTarget {
  androidArmv7,
  androidArm64,
  windowsX64,
  linuxX64,
  macOSArm64,
  macOSX64,
}

enum CoreLibraryBinaryError { format, architecture, incomplete }

class CoreLibraryBinaryException implements Exception {
  const CoreLibraryBinaryException(this.kind);

  final CoreLibraryBinaryError kind;

  @override
  String toString() => 'CoreLibraryBinaryException($kind)';
}

class CoreLibraryBinaryInfo {
  const CoreLibraryBinaryInfo({
    required this.format,
    required this.architectures,
  });

  final CoreLibraryFormat format;
  final Set<CoreLibraryArchitecture> architectures;
}

abstract final class CoreLibraryBinary {
  static const _elfMagic = [0x7f, 0x45, 0x4c, 0x46];

  static CoreLibraryBinaryInfo inspect(Uint8List bytes) {
    if (bytes.length < 4) _incomplete();
    if (_startsWith(bytes, _elfMagic)) return _inspectElf(bytes);
    if (bytes[0] == 0x4d && bytes[1] == 0x5a) return _inspectPe(bytes);
    if (_isMachOMagic(bytes)) return _inspectMachO(bytes);
    _formatMismatch();
  }

  static void validateTarget(
    CoreLibraryBinaryInfo binary,
    CoreLibraryTarget target,
  ) {
    final expectedFormat = switch (target) {
      CoreLibraryTarget.androidArmv7 ||
      CoreLibraryTarget.androidArm64 ||
      CoreLibraryTarget.linuxX64 => CoreLibraryFormat.elf,
      CoreLibraryTarget.windowsX64 => CoreLibraryFormat.pe,
      CoreLibraryTarget.macOSArm64 ||
      CoreLibraryTarget.macOSX64 => CoreLibraryFormat.machO,
    };
    if (binary.format != expectedFormat) {
      throw const CoreLibraryBinaryException(CoreLibraryBinaryError.format);
    }
    final expectedArchitecture = switch (target) {
      CoreLibraryTarget.androidArmv7 => CoreLibraryArchitecture.armv7,
      CoreLibraryTarget.androidArm64 ||
      CoreLibraryTarget.macOSArm64 => CoreLibraryArchitecture.arm64,
      CoreLibraryTarget.windowsX64 ||
      CoreLibraryTarget.linuxX64 ||
      CoreLibraryTarget.macOSX64 => CoreLibraryArchitecture.x86_64,
    };
    if (!binary.architectures.contains(expectedArchitecture)) {
      throw const CoreLibraryBinaryException(
        CoreLibraryBinaryError.architecture,
      );
    }
  }

  static CoreLibraryBinaryInfo _inspectElf(Uint8List bytes) {
    if (bytes.length < 16) _incomplete();
    final wordSize = bytes[4];
    if (wordSize != 1 && wordSize != 2) _formatMismatch();
    if (bytes[5] != 1 || bytes[6] != 1) _formatMismatch();
    final headerSize = wordSize == 1 ? 52 : 64;
    if (bytes.length < headerSize) _incomplete();
    final data = _data(bytes);
    if (data.getUint16(16, Endian.little) != 3) _formatMismatch();
    final machine = data.getUint16(18, Endian.little);
    final architecture = switch ((wordSize, machine)) {
      (1, 40) => CoreLibraryArchitecture.armv7,
      (2, 183) => CoreLibraryArchitecture.arm64,
      (2, 62) => CoreLibraryArchitecture.x86_64,
      _ => CoreLibraryArchitecture.other,
    };
    return CoreLibraryBinaryInfo(
      format: CoreLibraryFormat.elf,
      architectures: {architecture},
    );
  }

  static CoreLibraryBinaryInfo _inspectPe(Uint8List bytes) {
    if (bytes.length < 64) _incomplete();
    final data = _data(bytes);
    final peOffset = data.getUint32(0x3c, Endian.little);
    if (peOffset > bytes.length - 24) _incomplete();
    if (!_matches(bytes, peOffset, const [0x50, 0x45, 0, 0])) {
      _formatMismatch();
    }
    final machine = data.getUint16(peOffset + 4, Endian.little);
    final optionalHeaderSize = data.getUint16(peOffset + 20, Endian.little);
    final characteristics = data.getUint16(peOffset + 22, Endian.little);
    if (optionalHeaderSize < 2 ||
        peOffset + 24 + optionalHeaderSize > bytes.length) {
      _incomplete();
    }
    final optionalMagic = data.getUint16(peOffset + 24, Endian.little);
    if (machine != 0x8664 || (characteristics & 0x2000) == 0) {
      return const CoreLibraryBinaryInfo(
        format: CoreLibraryFormat.pe,
        architectures: {CoreLibraryArchitecture.other},
      );
    }
    if (optionalMagic != 0x20b) _formatMismatch();
    return const CoreLibraryBinaryInfo(
      format: CoreLibraryFormat.pe,
      architectures: {CoreLibraryArchitecture.x86_64},
    );
  }

  static bool _isMachOMagic(Uint8List bytes) {
    if (bytes.length < 4) return false;
    return _machOMagic(bytes) != null;
  }

  static _MachOMagic? _machOMagic(Uint8List bytes) {
    if (bytes.length < 4) return null;
    final magic = [bytes[0], bytes[1], bytes[2], bytes[3]];
    if (_sameBytes(magic, const [0xcf, 0xfa, 0xed, 0xfe])) {
      return const _MachOMagic(Endian.little, isFat: false, is64: true);
    }
    if (_sameBytes(magic, const [0xfe, 0xed, 0xfa, 0xcf])) {
      return const _MachOMagic(Endian.big, isFat: false, is64: true);
    }
    if (_sameBytes(magic, const [0xce, 0xfa, 0xed, 0xfe])) {
      return const _MachOMagic(Endian.little, isFat: false, is64: false);
    }
    if (_sameBytes(magic, const [0xfe, 0xed, 0xfa, 0xce])) {
      return const _MachOMagic(Endian.big, isFat: false, is64: false);
    }
    if (_sameBytes(magic, const [0xca, 0xfe, 0xba, 0xbe])) {
      return const _MachOMagic(Endian.big, isFat: true, is64: false);
    }
    if (_sameBytes(magic, const [0xbe, 0xba, 0xfe, 0xca])) {
      return const _MachOMagic(Endian.little, isFat: true, is64: false);
    }
    if (_sameBytes(magic, const [0xca, 0xfe, 0xba, 0xbf])) {
      return const _MachOMagic(Endian.big, isFat: true, is64: true);
    }
    if (_sameBytes(magic, const [0xbf, 0xba, 0xfe, 0xca])) {
      return const _MachOMagic(Endian.little, isFat: true, is64: true);
    }
    return null;
  }

  static CoreLibraryBinaryInfo _inspectMachO(Uint8List bytes) {
    final magic = _machOMagic(bytes)!;
    if (!magic.isFat) {
      final architecture = _inspectMachOSlice(
        bytes,
        0,
        bytes.length,
        magic.endian,
        is64: magic.is64,
      );
      return CoreLibraryBinaryInfo(
        format: CoreLibraryFormat.machO,
        architectures: {architecture},
      );
    }
    if (bytes.length < 8) _incomplete();
    final data = _data(bytes);
    final count = data.getUint32(4, magic.endian);
    final recordSize = magic.is64 ? 32 : 20;
    if (count == 0 || count > (bytes.length - 8) ~/ recordSize) _incomplete();
    final architectures = <CoreLibraryArchitecture>{};
    for (var index = 0; index < count; index++) {
      final recordOffset = 8 + index * recordSize;
      final cpuType = data.getInt32(recordOffset, magic.endian);
      final sliceOffset = magic.is64
          ? data.getUint64(recordOffset + 8, magic.endian)
          : data.getUint32(recordOffset + 8, magic.endian);
      final sliceSize = magic.is64
          ? data.getUint64(recordOffset + 16, magic.endian)
          : data.getUint32(recordOffset + 12, magic.endian);
      if (sliceOffset > bytes.length ||
          sliceSize > bytes.length - sliceOffset) {
        _incomplete();
      }
      final architecture = _architectureForMachO(cpuType);
      final sliceStart = sliceOffset.toInt();
      final sliceLength = sliceSize.toInt();
      if (sliceLength < 4) _incomplete();
      final sliceMagic = _machOMagic(
        Uint8List.sublistView(bytes, sliceStart, sliceStart + 4),
      );
      if (sliceMagic == null || sliceMagic.isFat) _formatMismatch();
      final sliceArchitecture = _inspectMachOSlice(
        bytes,
        sliceStart,
        sliceLength,
        sliceMagic.endian,
        is64: sliceMagic.is64,
      );
      if (sliceArchitecture != architecture) _formatMismatch();
      architectures.add(architecture);
    }
    return CoreLibraryBinaryInfo(
      format: CoreLibraryFormat.machO,
      architectures: architectures,
    );
  }

  static CoreLibraryArchitecture _inspectMachOSlice(
    Uint8List bytes,
    int offset,
    int length,
    Endian endian, {
    required bool is64,
  }) {
    final expectedHeaderSize = is64 ? 32 : 28;
    if (length < expectedHeaderSize ||
        offset + expectedHeaderSize > bytes.length) {
      _incomplete();
    }
    if (!is64) {
      throw const CoreLibraryBinaryException(
        CoreLibraryBinaryError.architecture,
      );
    }
    final data = _data(bytes);
    final architecture = _architectureForMachO(
      data.getInt32(offset + 4, endian),
    );
    final fileType = data.getUint32(offset + 12, endian);
    if (fileType != 6) _formatMismatch();
    return architecture;
  }

  static CoreLibraryArchitecture _architectureForMachO(int cpuType) =>
      switch (cpuType) {
        0x0100000c => CoreLibraryArchitecture.arm64,
        0x01000007 => CoreLibraryArchitecture.x86_64,
        _ => CoreLibraryArchitecture.other,
      };

  static ByteData _data(Uint8List bytes) =>
      ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes);

  static bool _startsWith(Uint8List bytes, List<int> prefix) =>
      _matches(bytes, 0, prefix);

  static bool _matches(Uint8List bytes, int offset, List<int> expected) {
    if (offset < 0 || offset + expected.length > bytes.length) return false;
    for (var index = 0; index < expected.length; index++) {
      if (bytes[offset + index] != expected[index]) return false;
    }
    return true;
  }

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  static Never _formatMismatch() =>
      throw const CoreLibraryBinaryException(CoreLibraryBinaryError.format);

  static Never _incomplete() =>
      throw const CoreLibraryBinaryException(CoreLibraryBinaryError.incomplete);
}

class _MachOMagic {
  const _MachOMagic(this.endian, {required this.isFat, required this.is64});

  final Endian endian;
  final bool isFat;
  final bool is64;
}
