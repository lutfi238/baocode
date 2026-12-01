import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;

/// A native ACP turn with access to project tools only through the parent
/// core's tool dispatcher. The runtime does not start in the project.
class AgySubagentDispatch {
  const AgySubagentDispatch(this.models, this.runtimeRoot, this.environment);

  final Map<String, String> models;
  final String runtimeRoot;
  final Map<String, String> environment;

  Future<String> Function(SubagentRequest)? forModel(String ref) {
    final model = models[ref];
    if (model == null) return null;
    return (request) => _run(model, request);
  }

  Future<String> _run(String model, SubagentRequest request) async {
    final cancel = request.cancel;
    cancel.check();
    final executable = await ManagedAgy(runtimeRoot).executable();
    final temp = await Directory.systemTemp.createTemp('baocode-acp-agent-');
    AcpConnection? connection;
    McpEndpoint? endpoint;
    try {
      final home = await Directory(p.join(temp.path, 'gemini')).create();
      final agents = await Directory(p.join(temp.path, '.agents', 'agents'))
          .create(recursive: true);
      const agent = 'baocode-delegated';
      await File(p.join(agents.path, '$agent.md')).writeAsString('''---
name: $agent
description: BaoCode delegated subagent
tools: [send_message]
inheritMcp: true
inheritCustomizations: false
---
Use the BaoCode MCP tools for project operations. They enforce this task's permissions.
''');
      final tools = <String, Map<String, Object?>>{
        for (final tool in request.tools)
          if (tool['name'] case final String name) name: tool,
      };
      endpoint = await McpHttpServer.start((message) async {
        final params = message['params'];
        final reply = <String, Object?>{'jsonrpc': '2.0', 'id': message['id']};
        switch (message['method']) {
          case 'initialize':
            reply['result'] = {
              'protocolVersion': '2025-03-26',
              'capabilities': {'tools': <String, Object?>{}},
              'serverInfo': {'name': 'BaoCode', 'version': '1'},
            };
          case 'tools/list':
            reply['result'] = {
              'tools': [
                for (final MapEntry(:key, :value) in tools.entries)
                  {
                    'name': key,
                    'description': value['description'],
                    'inputSchema': value['input_schema'],
                  },
              ],
            };
          case 'tools/call':
            if (params is! Map || !tools.containsKey(params['name'])) {
              reply['error'] = {'code': -32602, 'message': 'Unknown tool'};
              break;
            }
            final name = params['name'] as String;
            final args = params['arguments'];
            final result = await request.callTool(
              name,
              args is Map ? args.cast<String, Object?>() : const {},
            );
            reply['result'] = {
              'content': switch (result.content) {
                final List<Object?> blocks => blocks,
                final content => [
                  {'type': 'text', 'text': '$content'},
                ],
              },
              'isError': result.isError,
            };
          default:
            reply['error'] = {'code': -32601, 'message': 'Method not found'};
        }
        return reply;
      });
      final text = StringBuffer();
      String? session;
      Future<AcpConnection> open() async {
        cancel.check();
        final process = await Process.start(
          executable,
          [
            'acp',
            '--disable-telemetry',
            '--gemini-dir',
            home.path,
            '--sandbox',
            '--agent',
            agent,
          ],
          workingDirectory: temp.path,
          environment: {...environment, 'AGY_CLI_DISABLE_AUTO_UPDATE': 'true'},
        );
        final next = connection = AcpConnection(
          AcpProcessTransport(process),
          onRequest: (method, params) async {
            if (method == 'session/request_permission') {
              // This permits reaching the bridge, not executing a tool.
              // The core still authorizes the exact call on that endpoint.
              final call = params['toolCall'];
              if (call case {'kind': 'other', 'name': final String name}
                  when !cancel.isCancelled &&
                      tools.keys.any(
                        (tool) =>
                            'mcp_baocode_$tool'.toLowerCase() ==
                            name.toLowerCase(),
                      )) {
                for (final option in params['options'] as List? ?? const []) {
                  if (option case {
                    'kind': 'allow_once',
                    'optionId': final String id,
                  }) {
                    return {
                      'outcome': {'outcome': 'selected', 'optionId': id},
                    };
                  }
                }
              }
              return const {
                'outcome': {'outcome': 'cancelled'},
              };
            }
            throw AcpError(-32601, 'Method not available to a subagent');
          },
          onNotification: (method, params) {
            if (method == 'session/update' && params['sessionId'] == session) {
              if (params['update'] case {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': final String chunk},
              }) {
                text.write(chunk);
              }
            }
          },
        );
        await cancel
            .guard(next.request('initialize', agyHello))
            .timeout(const Duration(seconds: 60));
        return next;
      }

      final base = {
        'cwd': temp.path,
        'mcpServers': [
          {
            'name': 'baocode',
            'type': 'http',
            'url': endpoint.url.toString(),
            'headers': [
              for (final MapEntry(:key, :value) in endpoint.headers.entries)
                {'name': key, 'value': value},
            ],
          },
        ],
      };
      var acp = await open();
      final started = await cancel
          .guard(
            acp.request('session/new', {
              ...base,
              '_meta': {
                'antigravity': {
                  'systemPrompt': {'append': request.system},
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 60));
      session = started['sessionId'] as String?;
      if (session == null || session.isEmpty) {
        throw StateError('Antigravity did not start a subagent session.');
      }
      // ACP 1.5.20 discovers client MCP servers on session/new, but a custom
      // agent only sees their tools after that session is loaded again.
      acp.close();
      await acp.exited.timeout(const Duration(seconds: 10));
      acp = await open();
      await cancel
          .guard(acp.request('session/load', {...base, 'sessionId': session}))
          .timeout(const Duration(seconds: 60));
      await cancel
          .guard(
            acp.request('session/set_config_option', {
              'sessionId': session,
              'configId': 'model',
              'value': model,
            }),
          )
          .timeout(const Duration(seconds: 60));
      final result = await cancel
          .guard(
            acp.request('session/prompt', {
              'sessionId': session,
              'prompt': [
                {
                  'type': 'text',
                  'text': 'Task transcript:\n${jsonEncode(request.messages)}',
                },
              ],
            }),
          )
          .timeout(const Duration(minutes: 15));
      if (result['stopReason'] != 'end_turn' || text.isEmpty) {
        throw StateError(
          'Antigravity ended without a subagent report (${result['stopReason']}).',
        );
      }
      return text.toString();
    } finally {
      await endpoint?.close();
      if (connection case final live?) {
        live.close();
        await live.exited.timeout(const Duration(seconds: 10));
      }
      await temp.delete(recursive: true);
    }
  }
}
