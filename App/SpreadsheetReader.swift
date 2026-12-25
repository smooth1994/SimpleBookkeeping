import Foundation
import ZIPFoundation

/// Reads only the XML parts used by a single-sheet WeChat export, entirely in memory.
enum SpreadsheetReader {
    struct Cell {
        let text: String
        let numeric: Bool
    }
    typealias Row = [String: Cell]
    typealias Consumer = (Int, Row) throws -> Void

    static func read(_ url: URL, consume: @escaping Consumer) throws {
        let invalid = CSVFailure("无法读取 Excel 文件，请选择微信支付导出的原始 .xlsx 文件。")
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { throw invalid }
        let xml = SheetXML(consume: consume)
        for name in ["xl/workbook.xml", "xl/sharedStrings.xml", "xl/worksheets/sheet1.xml"] {
            guard let entry = archive[name] else {
                if name == "xl/sharedStrings.xml" { continue }
                throw invalid
            }
            let limit = 32 * 1024 * 1024
            let tooLarge = CSVFailure("账单过大，请在微信中分段导出后再导入。")
            guard entry.uncompressedSize <= limit else { throw tooLarge }
            var data = Data()
            do {
                let checksum = try archive.extract(entry) { chunk in
                    guard data.count + chunk.count <= limit else { throw tooLarge }
                    data.append(chunk)
                }
                guard checksum == entry.checksum, data.count == entry.uncompressedSize else { throw invalid }
            } catch let error as CSVFailure { throw error }
            catch { throw invalid }
            guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw invalid }
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.shouldProcessNamespaces = true
            parser.delegate = xml
            let success = parser.parse()
            if let failure = xml.failure { throw failure }
            guard success else { throw invalid }
        }
    }
}

private final class SheetXML: NSObject, XMLParserDelegate {
    private let consume: SpreadsheetReader.Consumer
    private var strings: [String] = []
    private var row: SpreadsheetReader.Row = [:]
    private var line = 0
    private var column = ""
    private var type = ""
    private var buffer = ""
    private var reading = false
    private var sheets = 0
    private(set) var failure: Error?

    init(consume: @escaping SpreadsheetReader.Consumer) { self.consume = consume }

    private func stop(_ parser: XMLParser, _ error: Error) {
        failure = error
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch element {
        case "workbookPr":
            if ["true", "1"].contains(attributes["date1904"] ?? "") {
                stop(parser, CSVFailure("账单日期系统不受支持，请使用微信原始文件。"))
            }
        case "sheet":
            sheets += 1
            if sheets > 1 { stop(parser, CSVFailure("请选择微信导出的单工作表账单。")) }
        case "row":
            line = Int(attributes["r"] ?? "") ?? line + 1
            row.removeAll(keepingCapacity: true)
        case "c":
            column = String((attributes["r"] ?? "").prefix(while: { $0.isLetter }))
            type = attributes["t"] ?? "n"
            buffer = ""
        case "si": buffer = ""
        case "v", "t": reading = true
        case "f": stop(parser, CSVFailure("第 \(line) 行含公式，请使用微信导出的原始账单。"))
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if reading { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        switch element {
        case "t", "v": reading = false
        case "si": strings.append(buffer)
        case "c":
            if type == "s" {
                guard let index = Int(buffer), strings.indices.contains(index) else {
                    stop(parser, CSVFailure("第 \(line) 行的文本索引无效。"))
                    return
                }
                buffer = strings[index]
            }
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                guard !column.isEmpty, row[column] == nil else {
                    stop(parser, CSVFailure("第 \(line) 行的单元格位置无效。"))
                    return
                }
                row[column] = .init(text: value, numeric: type == "n")
            }
        case "row":
            guard !row.isEmpty else { return }
            do { try consume(line, row) } catch { stop(parser, error) }
        default: break
        }
    }
}
