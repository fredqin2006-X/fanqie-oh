import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_binary.dart';

void main() {
  group('ELF shared libraries', () {
    test('accepts armv7 and arm64 for their matching Android targets', () {
      final armv7 = CoreLibraryBinary.inspect(_elf(wordSize: 1, machine: 40));
      final arm64 = CoreLibraryBinary.inspect(_elf(wordSize: 2, machine: 183));

      CoreLibraryBinary.validateTarget(armv7, CoreLibraryTarget.androidArmv7);
      CoreLibraryBinary.validateTarget(arm64, CoreLibraryTarget.androidArm64);
      expect(
        () => CoreLibraryBinary.validateTarget(
          armv7,
          CoreLibraryTarget.androidArm64,
        ),
        throwsA(
          isA<CoreLibraryBinaryException>().having(
            (error) => error.kind,
            'kind',
            CoreLibraryBinaryError.architecture,
          ),
        ),
      );
    });

    test('rejects a relocatable ELF object and truncated headers', () {
      final object = _elf(wordSize: 2, machine: 62, type: 1);
      expect(
        () => CoreLibraryBinary.inspect(object),
        throwsA(
          isA<CoreLibraryBinaryException>().having(
            (error) => error.kind,
            'kind',
            CoreLibraryBinaryError.format,
          ),
        ),
      );
      expect(
        () => CoreLibraryBinary.inspect(
          Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46]),
        ),
        throwsA(
          isA<CoreLibraryBinaryException>().having(
            (error) => error.kind,
            'kind',
            CoreLibraryBinaryError.incomplete,
          ),
        ),
      );
    });
  });

  test('accepts only x64 PE DLLs for Windows', () {
    final pe = CoreLibraryBinary.inspect(_pe(machine: 0x8664, isDll: true));
    CoreLibraryBinary.validateTarget(pe, CoreLibraryTarget.windowsX64);

    final executable = CoreLibraryBinary.inspect(
      _pe(machine: 0x8664, isDll: false),
    );
    expect(
      () => CoreLibraryBinary.validateTarget(
        executable,
        CoreLibraryTarget.windowsX64,
      ),
      throwsA(isA<CoreLibraryBinaryException>()),
    );
  });

  test('accepts thin and universal Mach-O dylibs with the host slice', () {
    final arm64 = CoreLibraryBinary.inspect(_thinMachO(cpuType: 0x0100000c));
    CoreLibraryBinary.validateTarget(arm64, CoreLibraryTarget.macOSArm64);
    final universal = CoreLibraryBinary.inspect(_fatMachO());
    CoreLibraryBinary.validateTarget(universal, CoreLibraryTarget.macOSArm64);
    CoreLibraryBinary.validateTarget(universal, CoreLibraryTarget.macOSX64);
  });

  test('rejects unknown containers', () {
    expect(
      () => CoreLibraryBinary.inspect(Uint8List.fromList([1, 2, 3, 4])),
      throwsA(
        isA<CoreLibraryBinaryException>().having(
          (error) => error.kind,
          'kind',
          CoreLibraryBinaryError.format,
        ),
      ),
    );
  });
}

Uint8List _elf({required int wordSize, required int machine, int type = 3}) {
  final bytes = Uint8List(wordSize == 1 ? 52 : 64);
  bytes.setRange(0, 4, const [0x7f, 0x45, 0x4c, 0x46]);
  bytes[4] = wordSize;
  bytes[5] = 1;
  bytes[6] = 1;
  final data = ByteData.sublistView(bytes);
  data.setUint16(16, type, Endian.little);
  data.setUint16(18, machine, Endian.little);
  return bytes;
}

Uint8List _pe({required int machine, required bool isDll}) {
  const peOffset = 0x80;
  final bytes = Uint8List(peOffset + 24 + 0xf0);
  bytes[0] = 0x4d;
  bytes[1] = 0x5a;
  final data = ByteData.sublistView(bytes);
  data.setUint32(0x3c, peOffset, Endian.little);
  bytes.setRange(peOffset, peOffset + 4, const [0x50, 0x45, 0, 0]);
  data.setUint16(peOffset + 4, machine, Endian.little);
  data.setUint16(peOffset + 20, 0xf0, Endian.little);
  data.setUint16(peOffset + 22, isDll ? 0x2022 : 0x0022, Endian.little);
  data.setUint16(peOffset + 24, 0x20b, Endian.little);
  return bytes;
}

Uint8List _thinMachO({required int cpuType}) {
  final bytes = Uint8List(32);
  bytes.setRange(0, 4, const [0xcf, 0xfa, 0xed, 0xfe]);
  final data = ByteData.sublistView(bytes);
  data.setUint32(4, cpuType, Endian.little);
  data.setUint32(12, 6, Endian.little);
  return bytes;
}

Uint8List _fatMachO() {
  final bytes = Uint8List(112);
  bytes.setRange(0, 4, const [0xca, 0xfe, 0xba, 0xbe]);
  final data = ByteData.sublistView(bytes);
  data.setUint32(4, 2, Endian.big);
  _fatSlice(bytes, data, record: 8, offset: 48, cpuType: 0x01000007);
  _fatSlice(bytes, data, record: 28, offset: 80, cpuType: 0x0100000c);
  return bytes;
}

void _fatSlice(
  Uint8List bytes,
  ByteData data, {
  required int record,
  required int offset,
  required int cpuType,
}) {
  data.setInt32(record, cpuType, Endian.big);
  data.setUint32(record + 8, offset, Endian.big);
  data.setUint32(record + 12, 32, Endian.big);
  bytes.setRange(offset, offset + 4, const [0xfe, 0xed, 0xfa, 0xcf]);
  data.setInt32(offset + 4, cpuType, Endian.big);
  data.setUint32(offset + 12, 6, Endian.big);
}
