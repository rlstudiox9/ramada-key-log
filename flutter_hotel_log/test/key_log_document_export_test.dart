import 'dart:convert';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ramada_key_log/models/key_issuance.dart';
import 'package:ramada_key_log/utils/key_log_document_export.dart';

void main() {
  final entry = KeyIssuanceItem(
    id: 'key-1',
    sNo: 1,
    shiftDate: '2026-10-28',
    shiftPeriod: 'Morning',
    issuedDateTime: '28-Oct-2026 08:00 AM',
    checkOutDate: '2026-10-29',
    issuingStaff: 'Jonayed',
    roomOrAccess: 'Room 405',
    guestOrHolderName: 'Guest One',
    qtyIssued: 2,
    qtyReturned: 1,
    returnedDateTime: '28-Oct-2026 10:00 AM',
    keyReceivedBy: 'Azizul',
  );

  test('creates an XLSX workbook with the issuance and return fields', () {
    final bytes = KeyLogDocumentExport.toExcel([entry]);

    expect(bytes.length, greaterThan(4));
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);
    expect(bytes[2], 0x03);
    expect(bytes[3], 0x04);
    final workbook = Excel.decodeBytes(bytes);
    expect(workbook.getDefaultSheet(), 'Key Log');
    final rows = workbook.tables['Key Log']!.rows;
    expect(rows, hasLength(2));
    expect((rows[1][8]?.value as IntCellValue).value, 2);
    expect((rows[1][9]?.value as IntCellValue).value, 1);
  });

  test('creates a PDF document', () async {
    final bytes = await KeyLogDocumentExport.toPdf([entry]);

    expect(
      utf8.decode(bytes.take(8).toList()),
      startsWith('%PDF-'),
    );
    expect(bytes.length, greaterThan(500));
  });
}
