// usage: compile-model In.mlpackage Out.mlmodelc     What Xcode's coremlc does, without needing Xcode.
import CoreML
let a = CommandLine.arguments, out = URL(fileURLWithPath: a[2]), made = try MLModel.compileModel(at: URL(fileURLWithPath: a[1]))
try? FileManager.default.removeItem(at: out); try FileManager.default.copyItem(at: made, to: out); try? FileManager.default.removeItem(at: made)
