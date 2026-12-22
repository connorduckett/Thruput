import SwiftUI

/// View-local state. Does what SwiftUI's State does, without the macro plugin that only ships with full Xcode,
/// so the app builds with just the Command Line Tools.
@propertyWrapper struct Local<T>: DynamicProperty {
    final class Box: ObservableObject { @Published var v: T; init(_ v: T) { self.v = v } }
    @StateObject private var box: Box
    init(wrappedValue: @autoclosure @escaping () -> T) { _box = StateObject(wrappedValue: Box(wrappedValue())) }
    var wrappedValue: T { get { box.v } nonmutating set { box.v = newValue } }
    var projectedValue: Binding<T> { let b = box; return Binding(get: { b.v }, set: { b.v = $0 }) }
}
