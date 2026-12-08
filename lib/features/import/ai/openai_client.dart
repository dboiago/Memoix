/// OpenAI (ChatGPT, Chat Completions API – vision + text)
// Uses vision + text together
// Forces JSON-only output (response_format json_object)
// Temperature is sent only where the model still accepts it
// (see ai_sampling_policy.dart); determinism comes from the JSON output
// format and the system prompt.

import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'ai_http_utils.dart';
import 'ai_provider.dart';
import 'ai_sampling_policy.dart';

class OpenAiClient {
  final String apiKey;
  final String model;

  OpenAiClient(this.apiKey, {required this.model});

  /// [omitSampling] drops every sampling parameter for this call only; used
  /// for the one-time retry after a provider rejects `temperature`.
  Future<Map<String, dynamic>> analyzeRecipe({
    required String systemPrompt,
    String? text,
    Uint8List? imageBytes,
    double temperature = 0.0,
    bool omitSampling = false,
  }) async {
    final messages = <Map<String, dynamic>>[
      {
        'role': 'system',
        'content': systemPrompt,
      },
      {
        'role': 'user',
        'content': _buildUserContent(text, imageBytes),
      }
    ];

    final client = http.Client();
    try {
      final request = http.Request(
        'POST',
        Uri.parse('https://api.openai.com/v1/chat/completions'),
      );
      request.headers.addAll({
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      });
      request.body = jsonEncode({
        'model': model,
        'messages': messages,
        if (!omitSampling &&
            shouldSendTemperature(AiProvider.openai, model))
          'temperature': temperature,
        'response_format': {'type': 'json_object'},
      });

      final streamed = await client.send(request);
      final body = await readAiResponse(streamed, 'OpenAI');
      final decoded = jsonDecode(body);
      return jsonDecode(decoded['choices'][0]['message']['content']);
    } finally {
      client.close();
    }
  }

  List<Map<String, dynamic>> _buildUserContent(
    String? text,
    Uint8List? imageBytes,
  ) {
    final content = <Map<String, dynamic>>[];

    if (text != null && text.trim().isNotEmpty) {
      content.add({
        'type': 'text',
        'text': text,
      });
    }

    if (imageBytes != null) {
      content.add({
        'type': 'image_url',
        'image_url': {
          'url': 'data:image/jpeg;base64,${base64Encode(imageBytes)}',
        },
      });
    }

    return content;
  }
}
