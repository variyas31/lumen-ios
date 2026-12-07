import Foundation

/// Normalises article URLs so the same story fetched via different feeds or with
/// tracking parameters maps to one article id.
public enum URLCanonicalizer {
    static let trackingPrefixes = ["utm_", "mc_", "pk_", "hsa_"]
    static let trackingNames: Set<String> = ["fbclid", "gclid", "dclid", "msclkid", "igshid", "ocid",
                                             "cmpid", "at_medium", "at_campaign", "at_custom1",
                                             "at_custom2", "at_custom3", "at_custom4", "ns_mchannel",
                                             "ns_source", "ns_campaign", "ns_linkname", "ns_fee",
                                             "ref", "ref_src", "rss", "src", "smid", "cid"]

    public static func canonical(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.scheme = "https"
        comps.host = comps.host?.lowercased()
        if let host = comps.host, host.hasPrefix("m.") { comps.host = "www." + host.dropFirst(2) }
        comps.fragment = nil
        if comps.port == 443 || comps.port == 80 { comps.port = nil }
        let kept = (comps.queryItems ?? []).filter { item in
            let name = item.name.lowercased()
            return !trackingNames.contains(name) && !trackingPrefixes.contains(where: { name.hasPrefix($0) })
        }.sorted { $0.name < $1.name }
        comps.queryItems = kept.isEmpty ? nil : kept
        if comps.path.count > 1 && comps.path.hasSuffix("/") { comps.path.removeLast() }
        return comps.url ?? url
    }

    /// Stable article id derived from the canonical URL.
    public static func articleID(for url: URL) -> String {
        String(TextKit.fnv1a64(canonical(url).absoluteString), radix: 16)
    }
}
