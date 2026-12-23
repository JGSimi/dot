import AppKit

enum BoardTool: String, CaseIterable, Codable {
    case pen, marker, eraser, select
}

/// Cor da tinta: guardada pelo nome, para o arquivo não depender dos valores do tema.
enum BoardInk: String, CaseIterable, Codable {
    case white, orange, yellow, green, blue, pink
}

/// Superfície de desenho da lousa: tinta, câmera, seleção e desfazer. Transparente: o fundo é de `BoardView`.
final class BoardCanvas: NSView {
    var tool = BoardTool.pen { didSet { onChange?() } }
    var ink = BoardInk.white { didSet { onChange?() } }
    /// Espessura em pontos da lousa (a tela multiplica pelo zoom).
    var lineWidth: CGFloat = 4 { didSet { onChange?() } }

    /// Canto superior esquerdo da vista, em pontos da lousa (y para baixo), e a escala.
    private(set) var origin = CGPoint.zero
    private(set) var zoom: CGFloat = 1
    private(set) var isEmpty = true
    private(set) var isDrawing = false
    private(set) var canUndo = false
    private(set) var canRedo = false

    /// Mudou ferramenta, cor, espessura, conteúdo, `isDrawing` ou o desfazer: a barra se atualiza.
    var onChange: (() -> Void)?
    /// A câmera mudou (a cada quadro do gesto): o fundo acompanha.
    var onCamera: (() -> Void)?

    /// `file` nil: nada é lido nem gravado.
    init(file: URL?) { super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc func undo(_ sender: Any?) {}
    @objc func redo(_ sender: Any?) {}
    func zoomIn() {}
    func zoomOut() {}
    func resetZoom() {}
    /// Enquadra todo o desenho.
    func showAll() {}
    /// Apaga tudo; dá para desfazer.
    func clear() {}
    /// Desenho inteiro com o fundo da lousa, para copiar ou exportar. `nil` se vazio.
    func image() -> NSImage? { nil }
    /// Grava já o que falta (ao sair da tela e ao fechar o app).
    func save() {}
}
