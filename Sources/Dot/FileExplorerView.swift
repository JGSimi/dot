import AppKit

/// Explorador de arquivos do dot atual. Fica escondido até ser pedido (ícone de pasta ou ⌘B).
final class FileExplorerView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    static let width: CGFloat = 260

    private let sky = DotSkyView(style: .files)
    private let header = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let outline = NSOutlineView()
    private(set) var tree: FileTree?

    var tool: SessionTool = .claude
    /// Manda "@caminho " para o prompt da sessão atual.
    var onMention: ((String) -> Void)?
    /// Abre o arquivo na pré-visualização ao lado da sessão.
    var onPreview: ((URL) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.explorer.cgColor

        sky.autoresizingMask = [.width, .height]
        sky.frame = bounds
        addSubview(sky)
        header.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        header.textColor = NSColor(white: 1, alpha: 0.85)
        header.lineBreakMode = .byTruncatingMiddle
        addSubview(header)

        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.rowHeight = 24
        outline.indentationPerLevel = 12
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        outline.style = .plain
        outline.focusRingType = .none
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)

        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 16, y: 14, width: bounds.width - 28, height: 18)
        scroll.frame = NSRect(x: 6, y: 42, width: bounds.width - 12, height: bounds.height - 42 - 8)
        outline.tableColumns.first?.width = scroll.contentSize.width
    }

    func show(tree: FileTree, title: String) {
        if self.tree !== tree {
            self.tree?.onChange = nil
            self.tree = tree
            tree.onChange = { [weak self] nodes in self?.reload(nodes) }
            outline.reloadData()
        }
        header.stringValue = title
        header.toolTip = tree.root.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func reload(_ nodes: [FileNode]) {
        for n in nodes {
            if n === tree?.root { outline.reloadData() } else { outline.reloadItem(n, reloadChildren: true) }
        }
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let tree else { return 0 }
        return tree.children(of: (item as? FileNode) ?? tree.root).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        tree!.children(of: (item as? FileNode) ?? tree!.root)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isDirectory ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? FileNode)?.url as NSURL?
    }

    // MARK: - Delegate

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ExplorerRowView() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let img = NSImageView()
            let txt = NSTextField(labelWithString: "")
            txt.font = NSFont.systemFont(ofSize: 12.5)
            txt.lineBreakMode = .byTruncatingMiddle
            img.translatesAutoresizingMaskIntoConstraints = false
            txt.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(img); c.addSubview(txt)
            c.imageView = img; c.textField = txt
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                img.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16),
                txt.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
                txt.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                txt.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = node.name
        let hidden = node.name.hasPrefix(".")
        cell.textField?.textColor = NSColor(white: 1, alpha: hidden ? 0.45 : 0.82)
        if let special = FileIcons.special(name: node.name, isDirectory: node.isDirectory) {
            cell.imageView?.image = special
            cell.imageView?.contentTintColor = nil
            cell.textField?.textColor = NSColor(white: 1, alpha: 0.9)
        } else {
            let symbol = node.isDirectory ? "folder" : "doc"
            cell.imageView?.image = .dots(symbol, side: 14)
            cell.imageView?.contentTintColor = node.isDirectory ? Theme.folderTint : Theme.icon
        }
        return cell
    }

    // MARK: - Ações

    private var clickedNode: FileNode? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        return row >= 0 ? outline.item(atRow: row) as? FileNode : nil
    }

    @objc private func doubleClicked() {
        guard let node = clickedNode else { return }
        if node.isDirectory {
            outline.isItemExpanded(node) ? outline.collapseItem(node) : outline.expandItem(node)
        } else {
            onPreview?(node.url)
        }
    }

    fileprivate func mention(_ node: FileNode) {
        onMention?(Mention.text(for: node.url, base: tree?.root.url))
    }
}

extension FileExplorerView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let node = clickedNode else { return }
        menu.addItem(ClosureMenuItem("Mencionar no \(tool.name)") { [weak self] in self?.mention(node) })
        if !node.isDirectory {
            menu.addItem(ClosureMenuItem("Abrir arquivo") { [weak self] in self?.onPreview?(node.url) })
            menu.addItem(ClosureMenuItem("Abrir no app padrão") { NSWorkspace.shared.open(node.url) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) })
        menu.addItem(ClosureMenuItem("Copiar caminho") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.url.path, forType: .string)
        })
    }
}

/// Linha selecionada com fundo suave arredondado, no lugar do azul do sistema.
final class ExplorerRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 0)
        NSColor(white: 1, alpha: 0.09).setFill()
        NSBezierPath(roundedRect: r, xRadius: Radius.control, yRadius: Radius.control).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}
