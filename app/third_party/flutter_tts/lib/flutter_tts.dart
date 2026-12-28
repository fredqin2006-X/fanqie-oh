import 'dart:async';

import 'package:flutter/services.dart';

typedef ErrorHandler = void Function(dynamic message);

class FlutterTts {
  static const MethodChannel _channel = MethodChannel('flutter_tts');

  VoidCallback? completionHandler;
  ErrorHandler? errorHandler;

  FlutterTts() {
    _channel.setMethodCallHandler(platformCallHandler);
  }

  Future<dynamic> speak(String text) async =>
      await _channel.invokeMethod('speak', text);

  Future<dynamic> setLanguage(String language) async =>
      await _channel.invokeMethod('setLanguage', language);

  Future<dynamic> setSpeechRate(double rate) async =>
      await _channel.invokeMethod('setSpeechRate', rate);

  Future<dynamic> setVolume(double volume) async =>
      await _channel.invokeMethod('setVolume', volume);

  Future<dynamic> setPitch(double pitch) async =>
      await _channel.invokeMethod('setPitch', pitch);

  Future<dynamic> setVoice(Map<String, String> voice) async =>
      await _channel.invokeMethod('setVoice', voice);

  Future<dynamic> stop() async => await _channel.invokeMethod('stop');

  Future<dynamic> get getVoices async =>
      await _channel.invokeMethod('getVoices');

  void setCompletionHandler(VoidCallback callback) {
    completionHandler = callback;
  }

  void setErrorHandler(ErrorHandler handler) {
    errorHandler = handler;
  }

  Future<dynamic> platformCallHandler(MethodCall call) async {
    switch (call.method) {
      case 'speak.onComplete':
      case 'synth.onComplete':
        completionHandler?.call();
        break;
      case 'speak.onError':
      case 'synth.onError':
        errorHandler?.call(call.arguments);
        break;
      default:
        break;
    }
  }
}
