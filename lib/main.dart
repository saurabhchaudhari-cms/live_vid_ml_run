import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LiveObjectDetectionApp());
}

class LiveObjectDetectionApp extends StatelessWidget {
  const LiveObjectDetectionApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Live Object Detection',
      theme: ThemeData(
        brightness: Brightness.dark,
        primarySwatch: Colors.red,
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF121212),
      ),
      home: const LiveDetectorPage(),
    );
  }
}

class LiveDetectorPage extends StatefulWidget {
  const LiveDetectorPage({super.key});

  @override
  State<LiveDetectorPage> createState() => _LiveDetectorPageState();
}

class _LiveDetectorPageState extends State<LiveDetectorPage>
    with WidgetsBindingObserver {
  CameraController? _cameraController;
  Detector? _detector;
  StreamSubscription? _subscription;
  List<Detection> _detections = [];
  bool _isDetecting = false;
  int _frameCount = 0;
  Size? _previewSize;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cameraController?.dispose();
    _detector?.stop();
    _subscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return;
    }
    if (state == AppLifecycleState.inactive) {
      _cameraController?.dispose();
      _cameraController?.stopImageStream();
    } else if (state == AppLifecycleState.resumed) {
      _initialize();
    }
  }

  Future<void> _initialize() async {
    try {
      // Start Detector Isolate FIRST to verify model loading
      try {
        debugPrint('Starting detector...');
        _detector = await Detector.start();
        _subscription = _detector!.resultsStream.listen((detections) {
          if (!mounted) return;
          setState(() {
            _detections = detections;
            _isDetecting = false; // Ready for next frame
          });
        });
        debugPrint('Detector started successfully.');
      } catch (e) {
        debugPrint('Failed to start detector: $e');
      }

      debugPrint('Initializing camera...');
      final cameras = await availableCameras();
      if (cameras.isEmpty) return;

      final camera = cameras.first; // Back camera usually
      _cameraController = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.yuv420
            : ImageFormatGroup.bgra8888,
      );

      await _cameraController!.initialize();
      _previewSize = _cameraController!.value.previewSize;
      debugPrint('Camera initialized. Preview size: $_previewSize');

      // Start Camera Stream
      debugPrint('Starting image stream...');
      await _cameraController!.startImageStream(_onCameraImage);
      if (mounted) setState(() {});
      debugPrint('Image stream started.');
    } catch (e) {
      debugPrint('Error initializing: $e');
    }
  }

  DateTime _lastProcessed = DateTime.now();

  void _onCameraImage(CameraImage image) {
    final now = DateTime.now();
    if (now.difference(_lastProcessed).inMilliseconds < 150) {
      return; // 🔥 throttle to ~6 FPS
    }
    if (_detector != null && !_isDetecting) {
      _isDetecting = true;
      _frameCount++;
      _detector!.processFrame(image);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final size = MediaQuery.of(context).size;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Detection'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      extendBodyBehindAppBar: true,
      body: Stack(
        fit: StackFit.expand,
        children: [
          CameraPreview(_cameraController!),
          if (_detections.isNotEmpty && _previewSize != null)
            _buildBoundingBoxes(size, _previewSize!),

          Positioned(
            bottom: 30,
            left: 20,
            right: 20,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.black26,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Objects: ${_detections.length}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Frame: $_frameCount',
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBoundingBoxes(Size screenSize, Size previewSize) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double previewH = previewSize.width; // 640
        final double previewW = previewSize.height; // 480 (rotated)

        final double screenW = screenSize.width;
        final double screenH = screenSize.height;

        final double scaleX = screenW / previewW;
        final double scaleY = screenH / previewH;
        final double scale = math.max(scaleX, scaleY);

        final double offsetX = (screenW - previewW * scale) / 2;
        final double offsetY = (screenH - previewH * scale) / 2;

        return Stack(
          children: _detections.map((detection) {
            final double left = detection.x * scale + offsetX;
            final double top = detection.y * scale + offsetY;
            final double width = detection.width * scale;
            final double height = detection.height * scale;

            return Positioned(
              left: left - (width / 2),
              top: top - (height / 2),
              width: width,
              height: height,
              child: BoxWidget(
                label: detection.className,
                score: detection.confidence,
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

class BoxWidget extends StatelessWidget {
  final String label;
  final double score;

  const BoxWidget({super.key, required this.label, required this.score});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.redAccent, width: 2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: const BoxDecoration(
              color: Colors.redAccent,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(6),
                bottomRight: Radius.circular(6),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              '$label ${(score * 100).toInt()}%',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class Detection {
  final double x, y, width, height, confidence;
  final int classId;
  final String className;

  Detection({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.confidence,
    required this.classId,
    required this.className,
  });
}

// ==================== DETECTOR SERVICE (ISOLATE) ====================

class Detector {
  static const String _modelPath = 'assets/model/best_float16.tflite';
  static const String _labelPath = 'assets/label/classes.txt';

  final SendPort _sendPort;
  final StreamController<List<Detection>> _resultsController =
      StreamController<List<Detection>>();
  final Isolate _isolate;
  bool _isReady = false;

  Detector._(this._isolate, this._sendPort);

  Stream<List<Detection>> get resultsStream => _resultsController.stream;

  static Future<Detector> start() async {
    // Ensure we have a valid token in the root isolate
    RootIsolateToken? rootToken = RootIsolateToken.instance;
    if (rootToken == null) {
      // This is the critical fix: ensure binding is initialized if token is null
      WidgetsFlutterBinding.ensureInitialized();
      rootToken = RootIsolateToken.instance;
    }

    if (rootToken == null) {
      throw Exception('Failed to get RootIsolateToken');
    }

    // Load labels in main isolate to avoid rootBundle issues in child isolate
    final labelsData = await rootBundle.loadString(_labelPath);

    // Copy model to temp file to avoid asset binding issues in isolate
    final modelData = await rootBundle.load(_modelPath);
    final tempDir = await getTemporaryDirectory();
    final tempModelPath = '${tempDir.path}/best_float16.tflite';
    final tempFile = File(tempModelPath);
    await tempFile.writeAsBytes(
      modelData.buffer.asUint8List(
        modelData.offsetInBytes,
        modelData.lengthInBytes,
      ),
    );

    final receivePort = ReceivePort();
    final isolate = await Isolate.spawn(
      _DetectorServer.run,
      receivePort.sendPort,
    );

    final sendPort = await receivePort.first as SendPort;
    final detector = Detector._(isolate, sendPort);

    // Send init command with token and loaded labels
    detector._sendPort.send([
      _CommandType.init,
      rootToken,
      tempModelPath, // Pass file path instead of asset path
      labelsData,
    ]);

    // Setup listener for handshake and results
    final responsePort = ReceivePort();
    detector._sendPort.send([_CommandType.handshake, responsePort.sendPort]);

    responsePort.listen((message) {
      if (message is List && message.isNotEmpty) {
        if (message[0] == _CommandType.result) {
          detector._resultsController.add(message[1] as List<Detection>);
        } else if (message[0] == _CommandType.ready) {
          detector._isReady = true;
          log('Detector is READY (received handshake)');
        }
      }
    });

    return detector;
  }

  void processFrame(CameraImage image) {
    if (_isReady) {
      // Safely extract data to pass to isolate
      // CRITICAL: We MUST copy the bytes because the underlying native buffer
      // might be closed by the camera plugin before the isolate processes it.
      final frameData = {
        'width': image.width,
        'height': image.height,
        'format': image.format.group.name,
        'planes': image.planes.map((plane) {
          return {
            'bytes': Uint8List.fromList(plane.bytes), // Force copy
            'bytesPerRow': plane.bytesPerRow,
            'bytesPerPixel': plane.bytesPerPixel,
          };
        }).toList(),
      };
      _sendPort.send([_CommandType.detect, frameData]);
    }
  }

  void stop() {
    _isolate.kill();
    _resultsController.close();
  }
}

enum _CommandType { init, handshake, detect, result, ready }

class _DetectorServer {
  static void run(SendPort sendPort) {
    try {
      final receivePort = ReceivePort();
      sendPort.send(receivePort.sendPort);
      final server = _DetectorServer(sendPort);
      receivePort.listen((message) async {
        await server._handleMessage(message);
      });
    } catch (e) {
      log('Detector Server Start Error: $e');
    }
  }

  final SendPort _mainSendPort;
  SendPort? _replyPort;
  Interpreter? _interpreter;
  List<String> _labels = [];

  List<int> _inputShape = [1, 640, 640, 3];
  List<List<int>> _outputShapes = [];

  static const double confThreshold = 0.1;
  static const double iouThreshold = 0.45;
  static const List<int> strides = [8, 16, 32];
  static const List<List<List<double>>> anchors = [
    [
      [10, 13],
      [16, 30],
      [33, 23],
    ],
    [
      [30, 61],
      [62, 45],
      [59, 119],
    ],
    [
      [116, 90],
      [156, 198],
      [373, 326],
    ],
  ];

  _DetectorServer(this._mainSendPort);

  Future<void> _handleMessage(dynamic message) async {
    final List<dynamic> args = message as List<dynamic>;
    final _CommandType type = args[0] as _CommandType;

    switch (type) {
      case _CommandType.init:
        try {
          final token = args[1] as RootIsolateToken;
          BackgroundIsolateBinaryMessenger.ensureInitialized(token);

          final modelPath = args[2] as String;
          final labelsData = args[3] as String;

          _labels = labelsData
              .split('\n')
              .map((e) => e.trim())
              .where((l) => l.isNotEmpty)
              .toList();

          // Load from file instead of asset to avoid binding issues
          _interpreter = Interpreter.fromFile(
            File(modelPath),
            options: InterpreterOptions()..threads = 4,
          );

          final inputTensor = _interpreter!.getInputTensor(0);
          _inputShape = inputTensor.shape;

          final outputTensors = _interpreter!.getOutputTensors();
          _outputShapes = outputTensors.map((t) => t.shape).toList();

          log(
            'Model initialized in Isolate. Input: $_inputShape, Outputs: $_outputShapes',
          );
        } catch (e) {
          log('Isolate Initialization Error: $e');
        }
        break;

      case _CommandType.handshake:
        _replyPort = args[1] as SendPort;
        if (_interpreter != null) {
          _replyPort?.send([_CommandType.ready]);
        }
        break;

      case _CommandType.detect:
        if (_interpreter == null || _replyPort == null) return;
        final frameData = args[1] as Map<String, dynamic>;
        try {
          final detections = await _runInference(frameData);
          _replyPort?.send([_CommandType.result, detections]);
        } catch (e, stack) {
          log('Inference error: $e');
          log(stack.toString());
        }
        break;

      default:
        break;
    }
  }

  Future<List<Detection>> _runInference(Map<String, dynamic> frameData) async {
    final img.Image? image = _convertCameraImage(frameData);
    if (image == null) return [];

    final targetSize = _inputShape[1];
    final preprocessed = _preprocessImageWithLetterbox(image, targetSize);
    final input = preprocessed['tensor'];
    final scale = preprocessed['scale'] as double;
    final padX = preprocessed['padX'] as int;
    final padY = preprocessed['padY'] as int;

    final outputs = <int, Object>{};
    for (int i = 0; i < _outputShapes.length; i++) {
      outputs[i] = _createBuffer(_outputShapes[i]);
    }

    _interpreter!.runForMultipleInputs([input], outputs);

    return _postProcess(outputs, image.width, image.height, scale, padX, padY);
  }

  img.Image? _convertCameraImage(Map<String, dynamic> frameData) {
    final format = frameData['format'] as String;
    if (format == 'yuv420') {
      return _convertYUV420(frameData);
    } else if (format == 'bgra8888') {
      return _convertBGRA8888(frameData);
    }
    return null;
  }

  img.Image _convertBGRA8888(Map<String, dynamic> frameData) {
    final planes = frameData['planes'] as List;
    final plane = planes[0] as Map;
    final bytes = plane['bytes'] as Uint8List;
    final width = frameData['width'] as int;
    final height = frameData['height'] as int;

    return img.Image.fromBytes(
      width: width,
      height: height,
      bytes: bytes.buffer,
      order: img.ChannelOrder.bgra,
    );
  }

  img.Image _convertYUV420(Map<String, dynamic> frameData) {
    final width = frameData['width'] as int;
    final height = frameData['height'] as int;
    final planes = frameData['planes'] as List;

    final yPlaneBytes = planes[0]['bytes'] as Uint8List;
    final uPlaneBytes = planes[1]['bytes'] as Uint8List;
    final vPlaneBytes = planes[2]['bytes'] as Uint8List;

    final yRowStride = planes[0]['bytesPerRow'] as int;
    final yPixelStride = planes[0]['bytesPerPixel'] as int;

    final uvRowStride = planes[1]['bytesPerRow'] as int;
    final uvPixelStride = planes[1]['bytesPerPixel'] as int;

    final image = img.Image(width: width, height: height);

    for (int h = 0; h < height; h++) {
      int uvh = (h / 2).floor();
      for (int w = 0; w < width; w++) {
        int uvw = (w / 2).floor();

        final yIndex = (h * yRowStride) + (w * yPixelStride);
        final int y = yPlaneBytes[yIndex];

        final uvIndex = (uvh * uvRowStride) + (uvw * uvPixelStride);

        final int uValue = uPlaneBytes[uvIndex] - 128;
        final int vValue = vPlaneBytes[uvIndex] - 128;

        int r = (y + (1.370705 * vValue)).round().clamp(0, 255);
        int g = (y - (0.337633 * uValue) - (0.698001 * vValue)).round().clamp(
          0,
          255,
        );
        int b = (y + (1.732446 * uValue)).round().clamp(0, 255);

        image.setPixelRgb(w, h, r, g, b);
      }
    }
    return image;
  }

  Map<String, dynamic> _preprocessImageWithLetterbox(
    img.Image image,
    int targetSize,
  ) {
    final origWidth = image.width;
    final origHeight = image.height;
    final scale = math.min(targetSize / origWidth, targetSize / origHeight);
    final newWidth = (origWidth * scale).round();
    final newHeight = (origHeight * scale).round();

    final resized = img.copyResize(image, width: newWidth, height: newHeight);
    final padX = ((targetSize - newWidth) / 2).floor();
    final padY = ((targetSize - newHeight) / 2).floor();

    final padded = img.Image(width: targetSize, height: targetSize);
    img.fill(padded, color: img.ColorRgb8(114, 114, 114));
    img.compositeImage(padded, resized, dstX: padX, dstY: padY);

    final tensor = List.generate(
      1,
      (_) => List.generate(
        targetSize,
        (y) => List.generate(targetSize, (x) {
          final pixel = padded.getPixel(x, y);
          return [pixel.r / 255.0, pixel.g / 255.0, pixel.b / 255.0];
        }),
      ),
    );

    return {'tensor': tensor, 'scale': scale, 'padX': padX, 'padY': padY};
  }

  Object _createBuffer(List<int> shape) {
    if (shape.isEmpty) return <double>[];
    if (shape.length == 1) return List<double>.filled(shape[0], 0.0);
    return List.generate(shape[0], (_) => _createBuffer(shape.sublist(1)));
  }

  List<Detection> _postProcess(
    Map<int, Object> outputs,
    int imgW,
    int imgH,
    double scale,
    int padX,
    int padY,
  ) {
    final allDetections = <Detection>[];
    double maxConfFound = 0.0;

    for (int headIdx = 0; headIdx < outputs.length; headIdx++) {
      final output = outputs[headIdx] as List;
      final anchorsData = output[0] as List;

      final numAnchors = anchorsData.length;
      final gridH = (anchorsData[0] as List).length;
      final gridW = ((anchorsData[0] as List)[0] as List).length;
      final numFeatures =
          (((anchorsData[0] as List)[0] as List)[0] as List).length;

      final stride = strides[headIdx];
      final headAnchors = anchors[headIdx];

      for (int anchorIdx = 0; anchorIdx < numAnchors; anchorIdx++) {
        final anchorData = anchorsData[anchorIdx] as List;
        final anchorW = headAnchors[anchorIdx][0];
        final anchorH = headAnchors[anchorIdx][1];

        for (int gy = 0; gy < gridH; gy++) {
          final rowData = anchorData[gy] as List;
          for (int gx = 0; gx < gridW; gx++) {
            final features = rowData[gx] as List;

            final tx = _getDouble(features[0]);
            final ty = _getDouble(features[1]);
            final tw = _getDouble(features[2]);
            final th = _getDouble(features[3]);
            final objConf = _sigmoid(_getDouble(features[4]));

            if (objConf < confThreshold) {
              if (objConf > maxConfFound) maxConfFound = objConf;
              continue;
            }

            double maxClassProb = 0.0;
            int bestClassId = -1;

            for (int c = 0; c < _labels.length && (5 + c) < numFeatures; c++) {
              final classProb = _sigmoid(_getDouble(features[5 + c]));
              if (classProb > maxClassProb) {
                maxClassProb = classProb;
                bestClassId = c;
              }
            }

            final confidence = objConf * maxClassProb;
            if (confidence > maxConfFound) maxConfFound = confidence;

            if (confidence < confThreshold) continue;

            final bx = ((_sigmoid(tx) * 2 - 0.5 + gx) * stride - padX) / scale;
            final by = ((_sigmoid(ty) * 2 - 0.5 + gy) * stride - padY) / scale;
            final bw = (math.pow(_sigmoid(tw) * 2, 2) * anchorW) / scale;
            final bh = (math.pow(_sigmoid(th) * 2, 2) * anchorH) / scale;

            allDetections.add(
              Detection(
                x: bx,
                y: by,
                width: bw,
                height: bh,
                confidence: confidence,
                classId: bestClassId,
                className: bestClassId >= 0 && bestClassId < _labels.length
                    ? _labels[bestClassId]
                    : 'Unknown',
              ),
            );
          }
        }
      }
    }

    if (allDetections.isEmpty && maxConfFound > 0.01) {
      log('No detections. Max confidence found: $maxConfFound');
    }

    return _nms(allDetections);
  }

  double _getDouble(dynamic value) {
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value is num) return value.toDouble();
    if (value is List && value.isNotEmpty) return _getDouble(value[0]);
    return 0.0;
  }

  double _sigmoid(double x) => 1.0 / (1.0 + math.exp(-x));

  List<Detection> _nms(List<Detection> boxes) {
    if (boxes.isEmpty) return [];
    boxes.sort((a, b) => b.confidence.compareTo(a.confidence));
    final selected = <Detection>[];

    while (boxes.isNotEmpty) {
      final current = boxes.removeAt(0);
      selected.add(current);
      boxes.removeWhere((other) {
        if (current.classId != other.classId) return false;
        final x1 = math.max(
          current.x - current.width / 2,
          other.x - other.width / 2,
        );
        final y1 = math.max(
          current.y - current.height / 2,
          other.y - other.height / 2,
        );
        final x2 = math.min(
          current.x + current.width / 2,
          other.x + other.width / 2,
        );
        final y2 = math.min(
          current.y + current.height / 2,
          other.y + other.height / 2,
        );
        if (x2 < x1 || y2 < y1) return false;
        final inter = (x2 - x1) * (y2 - y1);
        final union =
            (current.width * current.height) +
            (other.width * other.height) -
            inter;
        return (inter / union) > iouThreshold;
      });
    }
    return selected;
  }
}
