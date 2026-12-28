import AgentCore
import Foundation

public struct PageLink: Hashable, Codable, Sendable {
    public let text: String
    public let url: String

    public init(text: String, url: String) {
        self.text = text
        self.url = url
    }
}

public struct PageProduct: Hashable, Codable, Sendable {
    public let name: String
    public let price: String?
    public let currency: String?
}

/// What a page says, taken out of its layout. Always treated as data from a stranger.
public struct PageContent: Hashable, Codable, Sendable {
    public let url: String
    public let title: String
    public let text: String
    public let headings: [String]
    public let links: [PageLink]
    public let tables: [[[String]]]
    public let products: [PageProduct]
    /// The site asks to prove that a person is there, or to sign in.
    public let needsPerson: Bool

    public init(
        url: String, title: String, text: String, headings: [String] = [], links: [PageLink] = [], tables: [[[String]]] = [],
        products: [PageProduct] = [], needsPerson: Bool = false
    ) {
        self.url = url
        self.title = title
        self.text = text
        self.headings = headings
        self.links = links
        self.tables = tables
        self.products = products
        self.needsPerson = needsPerson
    }

    /// The price the site declares for its product, or the first one in the text.
    public var price: Price? {
        for product in products {
            if let text = product.price, let amount = PriceParser.amount(from: text) { return Price(amount: amount, currency: product.currency ?? "") }
        }
        return PriceParser.prices(in: text).first
    }

    public var json: JSONValue {
        var value: [String: JSONValue] = [
            "url": .string(url), "title": .string(title), "text": .string(text),
            "links": .array(links.prefix(30).map { ["text": .string($0.text), "url": .string($0.url)] }),
        ]
        if let price { value["price"] = .string("\(price.amount) \(price.currency)") }
        return .object(value)
    }
}

public enum SearchResults {
    /// Result links from a search page: outside the search engine, without advertising, one per page.
    public static func parse(_ page: PageContent, limit: Int = 8) -> [PageLink] {
        let engine = URL(string: page.url)?.host() ?? ""
        let engineDomain = engine.split(separator: ".").suffix(2).joined(separator: ".")
        var seen = Set<String>()
        var results: [PageLink] = []
        for link in page.links {
            guard !link.url.contains("ad_domain="), let url = target(of: link.url), let host = url.host(), !host.hasSuffix(engineDomain),
                ["http", "https"].contains(url.scheme), link.text.count > 3, seen.insert(host + url.path()).inserted
            else { continue }
            results.append(PageLink(text: link.text, url: url.absoluteString))
            if results.count == limit { break }
        }
        return results
    }

    /// Search engines wrap results in a redirect; the real address is in its `uddg` value.
    static func target(of address: String) -> URL? {
        guard let components = URLComponents(string: address) else { return nil }
        if let wrapped = components.queryItems?.first(where: { $0.name == "uddg" })?.value { return URL(string: wrapped) }
        return components.url
    }
}

enum PageScripts {
    /// Runs apart from the page's own scripts, so the page cannot change what it returns.
    static let extract = """
        const clean = (text) => (text || '').replace(/[\\t \\u00a0]+/g, ' ').replace(/\\n\\s*\\n+/g, '\\n').trim();
        const main = document.querySelector('main, article, [role=main]');
        const body = document.body;
        let text = clean(main && main.innerText.length > 400 ? main.innerText : (body ? body.innerText : ''));
        const products = [];
        const visit = (node) => {
          if (!node || typeof node !== 'object') return;
          if (Array.isArray(node)) { node.forEach(visit); return; }
          const type = [].concat(node['@type'] || []);
          if (type.includes('Product')) {
            const offer = [].concat(node.offers || [])[0] || {};
            const price = offer.price ?? offer.lowPrice ?? (offer.priceSpecification || {}).price;
            products.push({ name: String(node.name || ''), price: price == null ? null : String(price), currency: offer.priceCurrency || null });
          }
          if (node['@graph']) visit(node['@graph']);
        };
        document.querySelectorAll('script[type="application/ld+json"]').forEach((s) => { try { visit(JSON.parse(s.textContent)); } catch {} });
        const meta = document.querySelector('meta[property="product:price:amount"], meta[itemprop="price"], [itemprop="price"][content]');
        if (!products.length && meta) {
          const currency = document.querySelector('meta[property="product:price:currency"], [itemprop="priceCurrency"]');
          products.push({ name: document.title, price: meta.getAttribute('content'), currency: currency ? currency.getAttribute('content') : null });
        }
        const links = [...document.querySelectorAll('a[href]')]
          .map((a) => ({ text: clean(a.innerText).slice(0, 160), url: a.href }))
          .filter((l) => l.text && l.url.startsWith('http')).slice(0, 120);
        const tables = [...document.querySelectorAll('table')].slice(0, 5)
          .map((t) => [...t.rows].slice(0, 40).map((r) => [...r.cells].map((c) => clean(c.innerText).slice(0, 120))));
        const headings = [...document.querySelectorAll('h1, h2, h3')].map((h) => clean(h.innerText)).filter(Boolean).slice(0, 40);
        const challenge = document.querySelector('iframe[src*="captcha"], iframe[src*="challenges.cloudflare.com"], #challenge-form, .g-recaptcha');
        const needsPerson = text.length < 600 && (!!challenge || !!document.querySelector('input[type=password]'));
        return JSON.stringify({ url: location.href, title: document.title, text: text.slice(0, limit), headings, links, tables, products, needsPerson });
        """

    /// Fills fields by label. Passwords and payment fields are never touched.
    static let fill = """
        const norm = (s) => (s || '').toLowerCase().replace(/[^\\p{L}\\p{N}]+/gu, ' ').trim();
        const inputs = [...document.querySelectorAll('input, textarea, select')].filter((e) => e.offsetParent !== null && !e.disabled);
        const label = (e) => norm([e.labels && e.labels[0] ? e.labels[0].innerText : '', e.getAttribute('aria-label'), e.placeholder, e.name, e.id].join(' '));
        const refused = (e) => e.type === 'password' || e.type === 'file' || e.type === 'hidden' || (e.autocomplete || '').startsWith('cc-');
        const filled = [], missing = [], blocked = [];
        for (const [name, value] of Object.entries(fields)) {
          const target = inputs.find((e) => label(e).includes(norm(name)));
          if (!target) { missing.push(name); continue; }
          if (refused(target)) { blocked.push(name); continue; }
          if (target.type === 'checkbox' || target.type === 'radio') {
            target.checked = value === 'true';
          } else {
            const owner = target.tagName === 'SELECT' ? HTMLSelectElement : target.tagName === 'TEXTAREA' ? HTMLTextAreaElement : HTMLInputElement;
            Object.getOwnPropertyDescriptor(owner.prototype, 'value').set.call(target, value);
          }
          target.dispatchEvent(new Event('input', { bubbles: true }));
          target.dispatchEvent(new Event('change', { bubbles: true }));
          target.style.outline = '2px solid #C97B4A';
          filled.push(name);
          if (target.form) target.form.dataset.nebula = 'ready';
        }
        return JSON.stringify({ filled, missing, blocked });
        """

    static let readForm = """
        const form = document.querySelector('form[data-nebula=ready]');
        if (!form) return JSON.stringify({ found: false, action: '', values: {} });
        const values = {};
        for (const e of form.elements) if (e.name && e.value && e.type !== 'hidden' && e.type !== 'password') values[e.name] = String(e.value).slice(0, 300);
        return JSON.stringify({ found: true, action: form.action || location.href, values });
        """

    static let submit = """
        const form = document.querySelector('form[data-nebula=ready]');
        if (!form) return false;
        if (!form.reportValidity()) return false;
        form.requestSubmit();
        return true;
        """
}
