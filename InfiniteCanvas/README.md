# Infinite Canvas — سبورة رقمية لا نهائية للآيباد

تطبيق iPadOS أصلي (Swift + SwiftUI، بدون WebView) مستوحى من Excalidraw: رسم حر بالـ Apple Pencil،
أشكال هندسية دقيقة، نصوص، صور وملفات PDF، مع نظام ملفات ومجلدات متداخل وحفظ تلقائي.

> **ملاحظة مهمة:** هذا المشروع كُتب بالكامل كهيكل Xcode جاهز، لكنه **لم يُبنَ أو يُشغَّل** هنا، لأن بيئة v0
> تعمل على Linux ولا تحتوي على Xcode أو SwiftUI/PencilKit SDK. افتحه على Mac بـ Xcode 16 أو أحدث للبناء والتشغيل.

## التشغيل

1. افتح `InfiniteCanvas.xcodeproj` في Xcode 16 أو أحدث.
2. من Target → Signing & Capabilities اختر فريق التوقيع (Team) وغيّر `Bundle Identifier` إن لزم.
3. اختر جهاز iPad (iPadOS 17+) أو محاكي iPad ثم شغّل التطبيق (⌘R).

المشروع يستخدم `PBXFileSystemSynchronizedRootGroup`، لذلك أي ملف Swift تضيفه داخل مجلد
`InfiniteCanvas/` يُضاف تلقائيًا إلى الـ Target.

## خريطة المتطلبات

| المتطلب | التنفيذ |
| --- | --- |
| الشاشة الرئيسية – File Explorer | `Views/FileExplorer/*` + SwiftData (`FileItem`) + `FileLibrary`: إنشاء/فتح/إعادة تسمية/نقل/نسخ/حذف، مجلدات متداخلة، Grid/List، آخر حالة محفوظة |
| السبورة اللانهائية | `Camera` + `CanvasEngine` + `CanvasHostView`: تحريك وتكبير، شبكة اختيارية بالتنقيط، حفظ موقع الكاميرا ومستوى التكبير داخل `.board`، بلا حدود أو صفحات |
| Apple Pencil والكتابة | `PKCanvasView` كطبقة التقاط حيّة فقط (`.pencilOnly` = Palm Rejection + ضغط + ميلان)، ثم يُحوَّل كل خط إلى عنصر بإحداثيات العالم؛ الكتابة بالإصبع عبر `pointerPan` + `LiveStroke` |
| أدوات الرسم | Selection, Pen, Highlighter, Eraser, Rectangle, Square, Circle, Triangle, Diamond, Arrow, Line, Text, Image |
| الصور والعناصر | `PhotosPicker` و`fileImporter` (صور + PDF عبر `PDFImport`)، تحريك/تحجيم/تدوير، تحديد متعدد بـ Marquee، نسخ/لصق/تكرار، Group/Ungroup، ترتيب الطبقات |
| واجهة المستخدم | شريط علوي عائم، لوحة أدوات عائمة، لوحة خصائص للعناصر المحددة، لوحة قلم للـ Pen/Highlighter، Light/Dark تلقائي (يتكيّف لون العناصر مع الخلفية الداكنة) |
| التخزين والتصدير | حفظ تلقائي كل 1.2 ثانية وعند الخروج، `BoardStore` على `Application Support/InfiniteCanvas`، تصدير PNG وPDF (`BoardRenderer`) عبر Share Sheet، مصغّرات تلقائية للملفات |
| التقنيات | SwiftUI + PencilKit + UIKit (طبقة السبورة فقط) + Core Graphics (فسيفساء الرسم والتصدير) + SwiftData (الفهرس) + FileManager (المحتوى) |

## الإيماءات

- **إصبعان**: تحريك السبورة (Pan).
- **قرصة بإصبعين**: تكبير/تصغير حول نقطة القرصة.
- **قلم / إصبع (حسب الأداة)**: رسم، تحديد، سحب شكل، ممحاة، أو إزاحة.
- **Selection**: سحب على مساحة فارغة = تحديد مستطيل (Marquee)، سحب عنصر = تحريك، مقابض الزوايا = تحجيم، مقبض الدائرة العلوي = تدوير، نقرة مزدوجة على نص = تعديل.
- **إعداد "Draw with Finger"** من قائمة `⋯`: يجعل الإصبع يرسم بالـ Pen/Highlighter (التحريك حينها بإصبعين فقط).

## البنية

```
InfiniteCanvas/
├─ App/InfiniteCanvasApp.swift        @main + SwiftData container
├─ Models/                            BoardElement, ElementStyle, BoardTool, Camera, BoardDocument, FileItem, RGBAColor/Palette
├─ Engine/
│  ├─ CanvasGeometry.swift            إحداثيات محلية/عالمية، Hit testing، تحجيم/تدوير، أشكال
│  └─ CanvasEngine.swift              الحالة + الأدوات + التحديد + Undo/Redo + كل العمليات
├─ Rendering/
│  ├─ BoardRenderer.swift             Core Graphics: رسم العناصر + PNG + PDF + مصغّرات
│  ├─ TextLayout.swift                قياس النصوص
│  ├─ ImageStore.swift                كاش الصور
│  ├─ PDFImport.swift                 تحويل أول صفحة PDF إلى صورة
│  └─ UIImage+Storage.swift           تطبيع الصور للتخزين
├─ Persistence/
│  ├─ BoardStore.swift                FileManager: Boards / Thumbnails / Images
│  └─ FileLibrary.swift               عمليات SwiftData للملفات والمجلدات
├─ Theme/Theme.swift                  رموز الألوان والخطوط (Light/Dark)
└─ Views/
   ├─ FileExplorer/                   FileExplorerView, FileCardView, FileRowView, MoveSheet
   └─ Board/                          BoardView + CanvasHostView/Representable/SurfaceView + الشرائط واللوحات
```

### قرارات معمارية

- **محرك الرسم منفصل عن الواجهة**: `CanvasEngine` و`CanvasGeometry` لا يعرفان شيئًا عن UIKit/SwiftUI؛
  `CanvasHostView` ولوحات SwiftUI تستدعيها فقط.
- **إحداثيات عالم موحّدة**: `frame` لكل عنصر هو مستطيله غير المُدوَّر في العالم، و`rotation` يدور حول
  المركز؛ الرسم والـ hit testing والتحجيم والتصدير كلها تمر بنفس التحويل (`Camera`).
- **PencilKit للالتقاط فقط**: الـ PKCanvasView لا يتحرك ولا يتكبّر (scroll/zoom معطّلان)، وبعد رفع القلم
  تُحوَّل نقاط `PKStrokePath` (بإعادة معاينة حسب الضغط) إلى `BoardElement` بإحداثيات العالم ثم تُفرَّغ اللوحة؛
  لذلك يبقى الخط حادًّا عند أي تكبير ويشارك العناصر الأخرى نفس ترتيب الطبقات والـ Undo.
- **Dark Mode**: الخلفية الداكنة تستدعي رفع إضاءة ألوان العناصر المتجهة مع الحفاظ على الصبغة
  (`RGBAColor.adapted(forDarkMode:)`)، فلا يختفي الحبر الأسود ولا الصور.
- **التخزين**: SwiftData يحتفظ فقط بشجرة الملفات والمجلدات واسم المصغّرة؛ محتوى السبورة JSON في
  `Boards/<itemID>.board`، والصور المشتركة في `Images/<uuid>`، والكتابة تتم على Queue متسلسلة
  والإيقاف عند إغلاق السبورة يُكتب بشكل متزامن حتى لا تجاوز كتابة قديمة الحالة الأخيرة.

## ملاحظات وحدود

- يحتاج **Xcode 16+** (ملف المشروع بالإصدار 77) و**iPadOS 17+** (SwiftData و`navigationDestination(item:)`).
- استُخدمت واجهات PencilKit الحديثة: `PKStrokePath.interpolatedPoints(in:by:)` و`PKStroke.renderBounds`؛ إن ظهر
  اختلاف في الـ SDK لديك فراجع `CanvasHostView.makeStrokeElement(from:tool:)`.
- Pdf export يُصدَّر كصفحة واحدة بأبعاد محتوى السبورة (لا ترقيم صفحات).
- صور PDF المستوردة: الصفحة الأولى فقط.
- لم يتم اختبار الأداء على جهاز حقيقي من هنا؛ أرقام الكثافة (`limitDensity`) والسحب الجماعي لقطاعات الضغط
  في `BoardRenderer.drawStroke` جاهزة للتعديل حسب الحاجة.
