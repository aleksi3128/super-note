import SwiftUI
import WebKit

/// Bulle sous une formule manuscrite : la formule mise en forme, son LaTeX,
/// et de quoi la copier, l'insérer dans la note ou tracer la fonction.
struct FormulaBubble: View {
    let model: NoteEditorModel
    @State private var renderer = MathRenderer()
    @State private var containerSize: CGSize = .zero

    var body: some View {
        if let reading = model.formula, let anchor = model.formulaViewRect() {
            let width = min(460, max(containerSize.width - 32, 200))
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeFormula() }

                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: anchor.width + 12, height: anchor.height + 12)
                    .offset(x: anchor.minX - 6, y: anchor.minY - 6)
                    .allowsHitTesting(false)

                content(reading)
                    .frame(width: width)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .offset(x: min(max(16, anchor.midX - width / 2), max(16, containerSize.width - width - 16)),
                            y: bubbleY(anchor: anchor))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
        }
    }

    /// Sous l'encre s'il y a la place, sinon au-dessus.
    private func bubbleY(anchor: CGRect) -> CGFloat {
        let height: CGFloat = 230
        if anchor.maxY + 14 + height < containerSize.height - NoteEditorView.toolbarClearance { return anchor.maxY + 14 }
        return max(12, anchor.minY - 14 - height)
    }

    @ViewBuilder
    private func content(_ reading: NoteEditorModel.FormulaReading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Formule", systemImage: "x.squareroot").font(.headline)
                Spacer()
                Button { model.closeFormula() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer")
            }
            if let latex = reading.latex {
                MathView(latex: latex, renderer: renderer)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 110)
                Text(latex)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                let plottable = try? MathExpression.parse(latex: latex)
                HStack(spacing: 8) {
                    Button {
                        UIPasteboard.general.string = latex
                        model.gestureFeedback = .init(text: "LaTeX copié", symbol: "doc.on.doc")
                    } label: { Label("Copier LaTeX", systemImage: "doc.on.doc") }
                    Button {
                        Task {
                            if let image = await renderer.snapshot() { model.insertFormulaImage(image) }
                        }
                    } label: { Label("Insérer", systemImage: "text.below.photo") }
                    if let plottable {
                        Button { model.plotFormula(plottable) } label: { Label("Tracer", systemImage: "function") }
                    }
                }
                .buttonStyle(.bordered)
                .font(.subheadline)
            } else if let error = reading.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Lecture de la formule…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .padding(16)
    }
}

/// Mise en forme d'une formule LaTeX : Temml (inclus dans l'app, licence
/// MIT) la convertit en MathML, que WebKit affiche avec les polices
/// mathématiques du système. Tout se fait hors ligne.
@Observable
final class MathRenderer {
    @ObservationIgnored weak var webView: WKWebView?

    static let page: String = {
        let bundle = Bundle.main
        func resource(_ name: String, _ ext: String) -> String {
            bundle.url(forResource: name, withExtension: ext).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>\(resource("Temml-Local", "css"))
        html,body{margin:0;background:transparent;color:#000}
        #m{display:inline-block;padding:6px 10px;font-size:26px}</style>
        <script>\(resource("temml.min", "js"))</script></head>
        <body><div id="m"></div><script>
        function show(latex){
          const m=document.getElementById('m');
          try{temml.render('\\\\displaystyle '+latex,m,{throwOnError:false});}catch(e){m.textContent=latex;}
        }
        function box(){const r=document.getElementById('m').getBoundingClientRect();return [r.x,r.y,r.width,r.height];}
        </script></body></html>
        """
    }()

    /// Image de la formule affichée (fond transparent), à insérer dans la note.
    func snapshot() async -> UIImage? {
        guard let webView, let box = try? await webView.evaluateJavaScript("box()") as? [Double], box.count == 4 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
        configuration.afterScreenUpdates = true
        return try? await webView.takeSnapshot(configuration: configuration)
    }
}

private struct MathView: UIViewRepresentable {
    let latex: String
    let renderer: MathRenderer

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = true
        webView.navigationDelegate = context.coordinator
        context.coordinator.latex = latex
        webView.loadHTMLString(MathRenderer.page, baseURL: nil)
        renderer.webView = webView
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.latex != latex else { return }
        context.coordinator.latex = latex
        context.coordinator.show(in: webView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var latex = ""
        private var loaded = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            show(in: webView)
        }

        func show(in webView: WKWebView) {
            guard loaded, let data = try? JSONEncoder().encode(latex), let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("show(\(json))")
        }
    }
}
