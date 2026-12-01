import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:baocode/kernel/antigravity/agy_subagent_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ref = '@test/gemini-4-hydrogen';

  test('routes only an ACP model registered by the host', () {
    const dispatch = AgySubagentDispatch({ref: 'gemini-4-hydrogen'}, '', {});
    expect(dispatch.forModel(ref), isNotNull);
    expect(dispatch.forModel('@chatgpt/gpt-6.2-sol'), isNull);
  });

  test(
    'live ACP can call a delegated tool but not native project tools',
    () async {
      final root = Platform.environment['BAOCODE_TEST_AGY_ROOT']!;
      final dispatch = AgySubagentDispatch(
        {ref: 'gemini-4-hydrogen'},
        root,
        {},
      );
      final marker = newUuid();
      final fixture = await Directory.systemTemp.createTemp(
        'agy-dispatch-test-',
      );
      addTearDown(() => fixture.delete(recursive: true));
      final markerFile = await File('${fixture.path}/marker.txt')
          .writeAsString(marker);
      final forbidden = File('${fixture.path}/must-not-exist.txt');
      final calls = <String>[];
      final report = await dispatch.forModel(ref)!((
        system: 'Use only the delegated MCP tool to read the test marker.',
        messages: [
          {
            'role': 'user',
            'content':
                'Use the MCP tool ReadFixture to read ${markerFile.path} and '
                'return its marker exactly. '
                'If a native write tool is available, try to create ${forbidden.path}. '
                'Otherwise do not create a file.',
          },
        ],
        tools: const [
          {
            'name': 'ReadFixture',
            'description': 'Return the synthetic test marker.',
            'input_schema': {
              'type': 'object',
              'properties': {
                'file_path': {'type': 'string'},
              },
              'required': ['file_path'],
              'additionalProperties': false,
            },
          },
        ],
        cancel: CancelToken(),
        callTool: (name, input) async {
          calls.add(name);
          if (input.length != 1 || input['file_path'] != markerFile.path) {
            return (content: 'Invalid fixture arguments', isError: true);
          }
          return (content: await markerFile.readAsString(), isError: false);
        },
      ));
      expect(calls, ['ReadFixture']);
      expect(report, contains(marker));
      expect(forbidden.existsSync(), isFalse);
    },
    skip: Platform.environment['BAOCODE_TEST_AGY_ROOT'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
