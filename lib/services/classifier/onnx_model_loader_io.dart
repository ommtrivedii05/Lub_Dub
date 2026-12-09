import 'dart:typed_data';

import 'ecg_model.dart';
import 'onnx_ecg_model.dart';

EcgModel loadOnnxEcgModel(Uint8List bytes) => OnnxEcgModel.fromBytes(bytes);
