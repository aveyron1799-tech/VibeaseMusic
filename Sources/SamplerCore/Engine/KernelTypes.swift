@_exported import SamplerDSP

/// The C struct is plain data but imported without a Sendable conformance.
public struct SDPadParamsBox: @unchecked Sendable {
    public var value: SDPadParams
    public init(_ value: SDPadParams) { self.value = value }
}
