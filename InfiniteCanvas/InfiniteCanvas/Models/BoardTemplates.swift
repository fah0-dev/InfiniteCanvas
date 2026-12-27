import CoreGraphics
import Foundation

/// Ready-to-use multi-domain vector templates for Feasibility Studies, Business Model Canvas, SWOT,
/// Financial Dashboards and Active-Recall Study Notes.
enum BoardTemplateKind: String, CaseIterable, Identifiable {
    case feasibilityStudy
    case businessModelCanvas
    case swotAnalysis
    case financialDashboard
    case studyActiveRecall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feasibilityStudy: return "Feasibility Study (دراسة جدوى)"
        case .businessModelCanvas: return "Business Model Canvas (نموذج العمل)"
        case .swotAnalysis: return "SWOT Analysis (تحليل رباعي)"
        case .financialDashboard: return "Financial Budget (خطة مالية)"
        case .studyActiveRecall: return "Study & Recall (ملخص ومذاكرة)"
        }
    }

    var symbolName: String {
        switch self {
        case .feasibilityStudy: return "briefcase"
        case .businessModelCanvas: return "rectangle.split.3x3"
        case .swotAnalysis: return "square.grid.2x2"
        case .financialDashboard: return "chart.bar.doc.horizontal"
        case .studyActiveRecall: return "graduationcap"
        }
    }

    var defaultBoardName: String {
        switch self {
        case .feasibilityStudy: return "دراسة جدوى المشروع"
        case .businessModelCanvas: return "نموذج العمل التجاري BMC"
        case .swotAnalysis: return "تحليل SWOT"
        case .financialDashboard: return "الخطة المالية والميزانية"
        case .studyActiveRecall: return "ملخص ومراجعة دراسية"
        }
    }

    func buildElements(around origin: CGPoint = .zero) -> [BoardElement] {
        switch self {
        case .feasibilityStudy:
            return Self.makeFeasibilityStudy(origin: origin)
        case .businessModelCanvas:
            return Self.makeBMC(origin: origin)
        case .swotAnalysis:
            return Self.makeSWOT(origin: origin)
        case .financialDashboard:
            return Self.makeFinancialDashboard(origin: origin)
        case .studyActiveRecall:
            return Self.makeStudyRecall(origin: origin)
        }
    }

    // MARK: 1. Feasibility Study

    private static func makeFeasibilityStudy(origin: CGPoint) -> [BoardElement] {
        let frame1 = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x - 620, y: origin.y - 380, width: 580, height: 740),
            style: .shape(stroke: Palette.blue, fill: nil, width: 2),
            text: "1. السوق والتشغيل"
        )
        let frame2 = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x + 20, y: origin.y - 380, width: 640, height: 740),
            style: .shape(stroke: Palette.green, fill: nil, width: 2),
            text: "2. الجدوى المالية والمؤشرات"
        )

        let ideaCard = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 580, y: origin.y - 310, width: 240, height: 150),
            style: .sticky(fill: Palette.fillBlue, fontSize: 20),
            text: "فكرة المشروع والعميل\n• المشكلة المستهدفة\n• الشريحة الأساسية"
        )
        let opsCard = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 580, y: origin.y - 90, width: 240, height: 150),
            style: .sticky(fill: Palette.fillYellow, fontSize: 20),
            text: "خطة التشغيل\n• الموردون والتقنية\n• قنوات البيع والتسويق"
        )
        let riskCard = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 580, y: origin.y + 130, width: 240, height: 150),
            style: .sticky(fill: Palette.fillRed, fontSize: 20),
            text: "المخاطر والبدائل\n• مخاطر السوق\n• خطة الطوارئ"
        )
        let valueCard = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 290, y: origin.y - 90, width: 220, height: 150),
            style: .sticky(fill: Palette.fillGreen, fontSize: 20),
            text: "القيمة التنافسية\nلماذا يختارنا العميل؟"
        )

        let arrow1 = connectedArrow(from: ideaCard, to: opsCard, label: "تنفيذ")
        let arrow2 = connectedArrow(from: opsCard, to: valueCard, label: "ميزة")

        let kpi1 = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: origin.x + 55, y: origin.y - 315, width: 270, height: 130),
            style: .shape(stroke: Palette.ink, fill: Palette.fillNeutral, width: 1.5),
            kpiData: KPIData(title: "رأس المال التأسيسي", value: "85,000", delta: "استرداد خلال 8 أشهر", isPositive: true)
        )
        let kpi2 = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: origin.x + 350, y: origin.y - 315, width: 270, height: 130),
            style: .shape(stroke: Palette.ink, fill: Palette.fillGreen, width: 1.5),
            kpiData: KPIData(title: "صافي الربح الشهري", value: "10,500", delta: "+42% هامش صافي", isPositive: true)
        )

        let table = BoardElement(
            kind: .table,
            frame: CGRect(x: origin.x + 55, y: origin.y - 150, width: 565, height: 240),
            style: .shape(stroke: Palette.ink, fill: nil, width: 1.5),
            tableData: TableData.defaultFinancial()
        )

        let chart = BoardElement(
            kind: .chart,
            frame: CGRect(x: origin.x + 55, y: origin.y + 120, width: 565, height: 205),
            style: .shape(stroke: Palette.blue, fill: nil, width: 1.5),
            chartData: ChartData(
                kind: .bar,
                title: "مقارنة الإيرادات والتكاليف السنوية",
                labels: ["الإيرادات", "التشغيل", "رواتب وتسويق"],
                values: [300_000, 78_000, 96_000]
            )
        )

        return [frame1, frame2, ideaCard, opsCard, riskCard, valueCard, arrow1, arrow2, kpi1, kpi2, table, chart]
    }

    // MARK: 2. Business Model Canvas

    private static func makeBMC(origin: CGPoint) -> [BoardElement] {
        let outerFrame = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x - 625, y: origin.y - 390, width: 1250, height: 780),
            style: .shape(stroke: Palette.violet, fill: nil, width: 2),
            text: "Business Model Canvas — نموذج العمل التجاري"
        )
        let colW: CGFloat = 234
        let gap: CGFloat = 12
        let startX = origin.x - 605
        let topY = origin.y - 335
        let tallH: CGFloat = 460
        let halfH: CGFloat = (tallH - gap) / 2

        let blocks: [(CGRect, RGBAColor, String)] = [
            (CGRect(x: startX, y: topY, width: colW, height: tallH), Palette.fillNeutral, "الشركاء الرئيسيون\nKey Partners\n• "),
            (CGRect(x: startX + (colW + gap), y: topY, width: colW, height: halfH), Palette.fillBlue, "الأنشطة الرئيسية\nKey Activities\n• "),
            (CGRect(x: startX + (colW + gap), y: topY + halfH + gap, width: colW, height: halfH), Palette.fillBlue, "الموارد الرئيسية\nKey Resources\n• "),
            (CGRect(x: startX + (colW + gap) * 2, y: topY, width: colW, height: tallH), Palette.fillYellow, "القيمة المقترحة\nValue Proposition\n• "),
            (CGRect(x: startX + (colW + gap) * 3, y: topY, width: colW, height: halfH), Palette.fillViolet, "علاقات العملاء\nRelationships\n• "),
            (CGRect(x: startX + (colW + gap) * 3, y: topY + halfH + gap, width: colW, height: halfH), Palette.fillViolet, "القنوات\nChannels\n• "),
            (CGRect(x: startX + (colW + gap) * 4, y: topY, width: colW, height: tallH), Palette.fillGreen, "شرائح العملاء\nCustomer Segments\n• "),
            (CGRect(x: startX, y: topY + tallH + gap, width: (colW * 2.5) + gap * 1.5, height: 220), Palette.fillRed, "هيكل التكاليف — Cost Structure\n• "),
            (CGRect(x: startX + (colW * 2.5) + gap * 2.5, y: topY + tallH + gap, width: (colW * 2.5) + gap * 1.5, height: 220), Palette.fillGreen, "مصادر الإيرادات — Revenue Streams\n• "),
        ]
        let notes = blocks.map { rect, fill, title in
            BoardElement(kind: .stickyNote, frame: rect, style: .sticky(fill: fill, fontSize: 19), text: title)
        }
        return [outerFrame] + notes
    }

    // MARK: 3. SWOT Analysis

    private static func makeSWOT(origin: CGPoint) -> [BoardElement] {
        let frame = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x - 460, y: origin.y - 350, width: 920, height: 700),
            style: .shape(stroke: Palette.ink, fill: nil, width: 2),
            text: "تحليل SWOT الرباعي"
        )
        let w: CGFloat = 420
        let h: CGFloat = 295
        let cards: [(CGPoint, RGBAColor, String)] = [
            (CGPoint(x: origin.x - 430, y: origin.y - 295), Palette.fillGreen, "نقاط القوة (Strengths)\n• \n• "),
            (CGPoint(x: origin.x + 10, y: origin.y - 295), Palette.fillRed, "نقاط الضعف (Weaknesses)\n• \n• "),
            (CGPoint(x: origin.x - 430, y: origin.y + 20), Palette.fillBlue, "الفرص (Opportunities)\n• \n• "),
            (CGPoint(x: origin.x + 10, y: origin.y + 20), Palette.fillYellow, "التهديدات (Threats)\n• \n• "),
        ]
        return [frame] + cards.map { pt, fill, text in
            BoardElement(kind: .stickyNote, frame: CGRect(origin: pt, size: CGSize(width: w, height: h)), style: .sticky(fill: fill, fontSize: 22), text: text)
        }
    }

    // MARK: 4. Financial Dashboard

    private static func makeFinancialDashboard(origin: CGPoint) -> [BoardElement] {
        let frame = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x - 540, y: origin.y - 360, width: 1080, height: 720),
            style: .shape(stroke: Palette.green, fill: nil, width: 2),
            text: "لوحة التخطيط المالي والميزانية"
        )
        let kpi1 = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: origin.x - 500, y: origin.y - 300, width: 310, height: 130),
            style: .shape(stroke: Palette.ink, fill: Palette.fillGreen, width: 1.5),
            kpiData: KPIData(title: "إجمالي الدخل الشهري", value: "25,000", delta: "+12% عن الشهر السابق", isPositive: true)
        )
        let kpi2 = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: origin.x - 155, y: origin.y - 300, width: 310, height: 130),
            style: .shape(stroke: Palette.ink, fill: Palette.fillRed, width: 1.5),
            kpiData: KPIData(title: "إجمالي الالتزامات", value: "14,500", delta: "58% من الدخل", isPositive: false)
        )
        let kpi3 = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: origin.x + 190, y: origin.y - 300, width: 310, height: 130),
            style: .shape(stroke: Palette.ink, fill: Palette.fillBlue, width: 1.5),
            kpiData: KPIData(title: "الادخار والفائض", value: "10,500", delta: "+42% معدل ادخار", isPositive: true)
        )
        let table = BoardElement(
            kind: .table,
            frame: CGRect(x: origin.x - 500, y: origin.y - 135, width: 560, height: 450),
            style: .shape(stroke: Palette.ink, fill: nil, width: 1.5),
            tableData: TableData.defaultFinancial()
        )
        let chart = BoardElement(
            kind: .chart,
            frame: CGRect(x: origin.x + 90, y: origin.y - 135, width: 410, height: 280),
            style: .shape(stroke: Palette.violet, fill: nil, width: 1.5),
            chartData: ChartData(
                kind: .donut,
                title: "توزيع الميزانية",
                labels: ["تشغيل", "رواتب وتسويق", "فائض صافي"],
                values: [6500, 8000, 10500]
            )
        )
        let calcNote = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x + 90, y: origin.y + 165, width: 410, height: 150),
            style: .sticky(fill: Palette.fillYellow, fontSize: 20),
            text: "حسابات سريعة (اكتب = للحساب التلقائي):\n10500 * 12 = 126,000\n85000 / 10500 = 8.1"
        )
        return [frame, kpi1, kpi2, kpi3, table, chart, calcNote]
    }

    // MARK: 5. Study & Active Recall

    private static func makeStudyRecall(origin: CGPoint) -> [BoardElement] {
        let frame = BoardElement(
            kind: .frame,
            frame: CGRect(x: origin.x - 500, y: origin.y - 340, width: 1000, height: 680),
            style: .shape(stroke: Palette.blue, fill: nil, width: 2),
            text: "ملخص الوحدة والمراجعة النشطة"
        )
        let central = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 130, y: origin.y - 260, width: 260, height: 120),
            style: .sticky(fill: Palette.fillViolet, fontSize: 23),
            text: "الموضوع الرئيسي\nCore Concept"
        )
        let branchLeft = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x - 460, y: origin.y - 70, width: 270, height: 140),
            style: .sticky(fill: Palette.fillBlue, fontSize: 20),
            text: "المفهوم الأول\n• الفكرة الأساسية\n• مثال تطبيقي"
        )
        let branchRight = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: origin.x + 190, y: origin.y - 70, width: 270, height: 140),
            style: .sticky(fill: Palette.fillGreen, fontSize: 20),
            text: "المفهوم الثاني\n• القاعدة / القانون\n• ملاحظة مهمة"
        )
        let a1 = connectedArrow(from: central, to: branchLeft, label: "فرع ١")
        let a2 = connectedArrow(from: central, to: branchRight, label: "فرع ٢")

        let questionText = BoardElement(
            kind: .text,
            frame: CGRect(x: origin.x - 450, y: origin.y + 135, width: 420, height: 42),
            style: .text(color: Palette.ink, fontSize: 26),
            text: "سؤال مراجعة: ما هو قانون نقطة التعادل؟"
        )
        let answerText = BoardElement(
            kind: .text,
            frame: CGRect(x: origin.x - 450, y: origin.y + 195, width: 460, height: 42),
            style: .text(color: Palette.blue, fontSize: 26),
            text: "التكاليف الثابتة ÷ (السعر − التكلفة المتغيرة)"
        )
        // Study tape placed directly over `answerText` — tap it while studying to peek!
        let studyMask = BoardElement(
            kind: .studyTape,
            frame: CGRect(x: origin.x - 460, y: origin.y + 188, width: 490, height: 54),
            style: .shape(stroke: Palette.orange, fill: Palette.highlightYellow, width: 2),
            text: "اضغط لإظهار الإجابة"
        )

        return [frame, central, branchLeft, branchRight, a1, a2, questionText, answerText, studyMask]
    }

    private static func connectedArrow(from source: BoardElement, to target: BoardElement, label: String) -> BoardElement {
        let anchors = CanvasGeometry.connectorAnchorPoints(from: source, to: target)
        let box = CanvasGeometry.normalizedRect(anchors.start, anchors.end)
        return BoardElement(
            kind: .arrow,
            frame: box,
            style: .shape(stroke: Palette.ink, fill: nil, width: 2.5),
            points: [
                InkPoint(x: anchors.start.x - box.minX, y: anchors.start.y - box.minY),
                InkPoint(x: anchors.end.x - box.minX, y: anchors.end.y - box.minY),
            ],
            text: label,
            startTargetID: source.id,
            endTargetID: target.id
        )
    }
}
