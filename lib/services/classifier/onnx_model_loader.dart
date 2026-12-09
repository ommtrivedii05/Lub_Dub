// Picks the ONNX Runtime backend at compile time: it needs dart:ffi, which the
// web build does not have (there the model is reported as not available and the
// rule-based classifier is used).
export 'onnx_model_loader_stub.dart' if (dart.library.ffi) 'onnx_model_loader_io.dart';
