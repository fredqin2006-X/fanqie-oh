Chinese conversion dictionaries s2t.txt and t2s.txt are from
liuyueyi/quick-chinese-transfer tag 0.2.17 (transfer-core/src/main/resources/tc),
the same dictionary dependency used by the pinned legado_NG snapshot.
https://github.com/liuyueyi/quick-chinese-transfer/tree/0.2.17
The upstream pom.xml declares Apache License 2.0:
https://www.apache.org/licenses/LICENSE-2.0

The Dart consumer performs longest matching dictionary replacement and preserves
the snapshot's traditional-to-simplified exclusion list.
