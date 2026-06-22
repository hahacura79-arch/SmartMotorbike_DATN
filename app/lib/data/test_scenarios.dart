import '../models/test_scenario.dart';

// ==========================================================
// BỘ BÀI THỬ NGHIỆM T00–T10
//
// QUY ƯỚC VIẾT (quan trọng): người ĐI TEST không phải người lập trình.
// → Mọi câu chữ ở đây viết bằng lời thường, MÔ TẢ VIỆC PHẢI LÀM và VIỆC
//   PHẢI THẤY. Hạn chế tối đa từ viết tắt / thuật ngữ lệnh. Khi buộc dùng
//   thuật ngữ thì giải thích ngay trong ngoặc.
// → Thao tác trên app = BẤM NÚT có sẵn (AUTO / TAY / ARM / OFF, hoặc GIỮ
//   mũi tên lên/xuống ở bảng điều khiển nhỏ), KHÔNG gõ lệnh.
// ==========================================================

// ==========================================================
// CÁC BIỂU ĐỒ — hiện trên màn hình lúc test (thời gian thực) + trong file PDF
// ==========================================================
const kPositionChart = TestChartDef(
  title: 'Vị trí 2 xi-lanh (trái / phải)',
  yUnit: 'mm',
  minY: 0,
  maxY: 100,
  series: [
    ChartSeriesDef(field: TelemetryField.posL, label: 'xi-lanh trái'),
    ChartSeriesDef(field: TelemetryField.posR, label: 'xi-lanh phải'),
  ],
);

const kCurrentChart = TestChartDef(
  title: 'Dòng điện 2 xi-lanh (trái / phải)',
  yUnit: 'A',
  minY: -8,
  maxY: 8,
  series: [
    ChartSeriesDef(field: TelemetryField.currentL, label: 'dòng trái'),
    ChartSeriesDef(field: TelemetryField.currentR, label: 'dòng phải'),
  ],
);

const kSpeedFiltChart = TestChartDef(
  title: 'Tốc độ xe: đo trực tiếp và sau khi làm mượt',
  yUnit: 'km/h',
  minY: 0,
  maxY: 22,
  series: [
    ChartSeriesDef(field: TelemetryField.speed, label: 'đo trực tiếp'),
    ChartSeriesDef(field: TelemetryField.speedFilt, label: 'đã làm mượt'),
  ],
);

const kSfChart = TestChartDef(
  title: 'Mức chống chân theo tốc độ (%)',
  yUnit: '%',
  minY: 0,
  maxY: 105,
  series: [ChartSeriesDef(field: TelemetryField.sfPct, label: 'mức chống (%)')],
);

const kSteerLiftChart = TestChartDef(
  title: 'Góc lái và độ nhấc chân khi cua',
  yUnit: '° / mm',
  minY: -45,
  maxY: 45,
  series: [
    ChartSeriesDef(field: TelemetryField.steer, label: 'góc lái (°)'),
    ChartSeriesDef(field: TelemetryField.turnLift, label: 'độ nhấc chân (mm)'),
  ],
);

const kBalanceChart = TestChartDef(
  title: 'Độ nghiêng thân xe (lúc cân bằng)',
  yUnit: '°',
  minY: -12,
  maxY: 12,
  series: [
    ChartSeriesDef(field: TelemetryField.bodyRoll, label: 'nghiêng thân xe'),
    ChartSeriesDef(field: TelemetryField.roll, label: 'nghiêng đầu xe'),
  ],
);

// CỐ Ý TÁCH RIÊNG nghiêng-thân và góc-lái thành 2 biểu đồ:
// góc lái tính bằng tích phân gz (rẽ trái/phải, trả về giữa), còn nghiêng thân
// hiện vẫn bị TRÔI theo góc lái (coupling chưa fix) → để chung dễ hiểu nhầm là
// chúng liên quan nhau. Nghiêng thân đi cùng chúi (cùng là góc tư thế thật).
const kBodyTiltChart = TestChartDef(
  title: 'Nghiêng thân xe và chúi trước-sau',
  yUnit: '°',
  minY: -20,
  maxY: 20,
  series: [
    ChartSeriesDef(field: TelemetryField.bodyRoll, label: 'nghiêng thân'),
    ChartSeriesDef(field: TelemetryField.pitch, label: 'chúi trước-sau'),
  ],
);

const kSteerChart = TestChartDef(
  title: 'Góc lái (rẽ trái/phải, trả về giữa)',
  yUnit: '°',
  minY: -45,
  maxY: 45,
  series: [
    ChartSeriesDef(field: TelemetryField.steer, label: 'góc lái'),
  ],
);

const kTofChart = TestChartDef(
  title: 'Khoảng cách cảm biến gầm xe (trái / phải)',
  yUnit: 'mm',
  minY: 0,
  maxY: 700,
  series: [
    ChartSeriesDef(field: TelemetryField.tofL, label: 'gầm trái'),
    ChartSeriesDef(field: TelemetryField.tofR, label: 'gầm phải'),
  ],
);

// Mỗi bài T00–T10 tự khai báo `charts:` nên trả thẳng danh sách đó.
List<TestChartDef> chartRequirementsFor(TestScenario scenario) =>
    scenario.charts;

// Số đo dùng lại cho nhiều bài (người test điền sau khi đo trên đồ thị).
const _smBalanceTime = SubMetricDef(
  key: 'balance_time_s',
  label: 'Thời gian lấy lại cân bằng (đến khi nghiêng dưới 1°)',
  unit: 'giây',
);
const _smRollMax = SubMetricDef(
  key: 'roll_max_deg',
  label: 'Độ nghiêng thân lớn nhất',
  unit: '°',
);

// ==========================================================
// BỘ BÀI THỬ NGHIỆM (T00–T10) — viết theo việc đã làm thật với xe
// ==========================================================
const List<TestScenario> kTestScenarios = [
  // ───────────── NHÓM 0: KIỂM TRA CẢM BIẾN ─────────────
  TestScenario(
    id: 'T00',
    title: 'Kiểm tra cảm biến đọc đúng và ổn định',
    category: TestCategory.bench,
    purpose:
        'Bài làm nền trước mọi chế độ tự động. Phải chắc mọi cảm biến đọc đúng '
        'và ít nhiễu: tốc độ, các góc nghiêng thân / góc lái / chúi trước-sau, '
        'dòng điện và vị trí 2 xi-lanh, cảm biến gầm xe, điện áp. Nếu cảm biến '
        'sai thì mọi thứ sau đều sai.',
    preCondition: [
      'Xe đã kết nối Bluetooth với điện thoại, số liệu đang chạy đều.',
      'Xe được kê chắc, bánh sau quay tự do được bằng tay.',
      'Tay lái để thẳng (về giữa) và đã canh góc lái về 0.',
    ],
    steps: [
      '1. Bấm GHI để bắt đầu thu số liệu.',
      '2. Để xe đứng yên khoảng 10 giây (xem mức nhiễu khi không làm gì).',
      '3. Lấy tay quay bánh sau nhanh dần rồi chậm lại về 0 (xem tốc độ).',
      '4. Xoay tay lái: trái – về giữa – phải (xem góc lái đổi theo).',
      '5. Nghiêng cả thân xe sang trái rồi phải NHƯNG KHÔNG xoay tay lái '
          '(xem máy có phân biệt được "nghiêng thân" với "đánh lái" không).',
      '6. Bấm nút TAY, giữ mũi tên lên/xuống cho từng xi-lanh chạy ra/vào hết '
          'cỡ (xem vị trí chạy đủ 0–100 mm, dòng vọt khi chạy).',
      '7. Bấm DỪNG, rồi xuất file PDF + CSV.',
    ],
    expected:
        'Tốc độ "đã làm mượt" êm hơn "đo trực tiếp". Xoay lái thì góc lái đổi; '
        'chỉ nghiêng thân (không lái) thì góc lái gần như đứng yên. Vị trí 2 '
        'xi-lanh chạy đủ 0–100 mm, lúc nghỉ dòng gần 0. Cảm biến gầm xe ra số '
        'đều, không mất tín hiệu.',
    passCriteria: [
      'Tốc độ "đã làm mượt" không nhảy số vô lý.',
      'Lúc nghỉ dòng điện dưới 0,3 A; khi cho xi-lanh chạy thì dòng vọt rõ.',
      'Vị trí 2 xi-lanh đọc đủ 0–100 mm và đều tay.',
      'Nghiêng thân mà không lái thì góc lái vẫn nhỏ (phân biệt được).',
      'Cảm biến gầm trái/phải ra số đều, không báo lỗi.',
    ],
    failCriteria: [
      'Có cảm biến chết hoặc đọc lệch nhiều.',
      'Tốc độ "đã làm mượt" vẫn giật mạnh.',
      'Nghiêng thân bị máy hiểu nhầm thành đánh lái.',
    ],
    charts: [
      kSpeedFiltChart,
      kBodyTiltChart,
      kSteerChart,
      kPositionChart,
      kCurrentChart,
    ],
  ),

  // ───────────── NHÓM 1: ĐỨNG YÊN / RẤT CHẬM ─────────────
  TestScenario(
    id: 'T01',
    title: 'Hạ chân chống trên nền có đá / gồ ghề',
    category: TestCategory.bench,
    purpose:
        'Kiểm tra: khi hạ chân mà gặp vật cản (cục đá, gờ), chân phải DỪNG '
        'ngay tại chỗ chạm chứ không cố đâm xuống tiếp; và sau khi 2 chân '
        'chạm đất thì xe lấy lại cân bằng nhanh.',
    preCondition: [
      'Xe kê chắc; đặt 1 cục đá hoặc gờ dưới một bên chân.',
      'Đã bấm ARM (mở khóa cho phép xi-lanh chạy), sẵn sàng bật TỰ ĐỘNG.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Bấm nút AUTO (chế độ tự động). Quan sát 2 chân tự hạ xuống.',
      '3. Chân nào chạm cục đá phải dừng ngay tại đó; chân kia hạ tới khi '
          'chạm nền.',
      '4. Xem xe tự cân bằng — màn hình nhỏ trên xe hiện "CAN HOLD" (đã cân '
          'bằng và giữ yên).',
      '5. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân chạm đá dừng đúng tại vị trí cục đá (không duỗi hết cỡ xuống). '
        'Khi cả 2 chân chạm, xe lấy lại cân bằng (nghiêng dưới 1°) trong chưa '
        'tới 1,5 giây.',
    passCriteria: [
      'Chân dừng đúng tại vật cản (không duỗi hết hành trình).',
      'Thời gian lấy lại cân bằng dưới 1,5 giây.',
      'Không ép quá (dòng điện không kẹt ở mức cao kéo dài).',
    ],
    failCriteria: [
      'Chân vẫn đâm xuống hết cỡ dù có đá chặn.',
      'Cân bằng lâu hơn 2,5 giây hoặc cứ rung qua lại.',
    ],
    charts: [kPositionChart, kBalanceChart, kCurrentChart],
    subMetrics: [_smBalanceTime, _smRollMax],
  ),
  TestScenario(
    id: 'T02',
    title: 'Cân bằng khi đứng yên + bẻ lái không nhấc chân',
    category: TestCategory.bench,
    purpose:
        'Hai việc khi xe đứng/rất chậm: (1) bị nghiêng rồi thả thì kéo về '
        'thẳng nhanh và êm; (2) bẻ lái trái/phải thì 2 chân GIỮ NGUYÊN, chỉ '
        'cân bằng, KHÔNG nhấc xi-lanh (lúc đứng yên không trợ-cua).',
    preCondition: [
      'Xe đang ở chế độ TỰ ĐỘNG, 2 chân đang chống, đã cân bằng (màn hình '
          'trên xe hiện "CAN HOLD").',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Lấy tay đẩy xe nghiêng khoảng 5–8° và GIỮ yên 2 giây.',
      '3. Thả tay ra — quan sát xe tự kéo về thẳng (0°). Làm lại cho bên kia.',
      '4. Khi xe đang đứng cân bằng, xoay tay lái sang TRÁI rồi PHẢI khoảng '
          '20–30° và giữ vài giây → quan sát 2 chân vẫn GIỮ NGUYÊN, không bị '
          'nhấc lên.',
      '5. Trả lái về giữa.',
      '6. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Sau khi thả tay, độ nghiêng về dưới 1,8° trong chưa tới 1,5 giây, lố '
        'dưới 2°, không rung kéo dài. Khi bẻ lái lúc đứng yên, độ nhấc chân '
        'gần như bằng 0, xe vẫn giữ thế chống.',
    passCriteria: [
      'Về dưới 1,8° trong chưa tới 1,5 giây.',
      'Vượt quá (lố) dưới 2°, không rung qua lại không dứt.',
      'Bẻ lái lúc đứng: độ nhấc chân ≈ 0, 2 chân vẫn chống.',
    ],
    failCriteria: [
      'Về chậm hơn 2,5 giây hoặc rung kéo dài; một chân rút hết mất thế chống.',
      'Bẻ lái lúc đứng mà chân bị nhấc lên.',
    ],
    charts: [kBalanceChart, kPositionChart, kSteerLiftChart],
    subMetrics: [_smBalanceTime, _smRollMax],
  ),

  // ───────────── NHÓM 2: TRÊN BÀN (quay bánh bằng tay) ─────────────
  TestScenario(
    id: 'T03',
    title: 'Chân tự thu/hạ theo từng mức tốc độ',
    category: TestCategory.bench,
    purpose:
        'Kiểm tra chân tự rút lên khi xe nhanh và hạ xuống khi xe chậm, theo '
        'từng MỨC (chống đầy → cruise → các bậc nâng → nâng hết). Đồng thời '
        'kiểm tra chân KHÔNG bị nhấp nhả khi tốc độ dao động quanh ranh giới '
        'giữa 2 mức (nhờ có vùng trễ).',
    preCondition: [
      'Để mặc định ngưỡng nấc ở tab Cài Đặt: chống đầy 3, bắt đầu nâng 7, '
          'nâng hết 10, bắt đầu hạ 14 km/h.',
      'Xe ở chế độ TỰ ĐỘNG, 2 chân đang chống, bánh sau quay tự do được.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Quay bánh nhanh dần 0 → khoảng 12 km/h (xem chân rút lên theo từng '
          'mức; tới ~10 km/h thì nâng hết).',
      '3. Giữ bánh quay quanh ~8–9 km/h khoảng 10 giây (gần ranh giới giữa 2 '
          'mức — xem chân có bị nhấp nhả không).',
      '4. Để bánh chậm dần về 0 (xem chân hạ xuống theo từng mức và dò chạm '
          'đất lại).',
      '5. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân đổi mức đúng ngưỡng tốc độ (lệch khoảng 1 km/h là được). Khi tốc '
        'độ dao động quanh ranh giới, chân nằm yên (không nhấp nhả).',
    passCriteria: [
      'Chân đổi mức đúng theo tốc độ.',
      'Khi tốc độ lượn quanh ranh giới: chân đứng yên (không nhấp nhả).',
      'Từ 10 km/h trở lên: nâng hết và khóa chốt lại.',
    ],
    failCriteria: [
      'Chân nhấp nhả liên tục.',
      'Chân không thu/hạ theo tốc độ.',
    ],
    charts: [kSpeedFiltChart, kSfChart, kPositionChart],
  ),
  TestScenario(
    id: 'T04',
    title: 'Xoay lái khi đang lăn chậm → nhấc/đẩy chân vào cua',
    category: TestCategory.bench,
    purpose:
        'Khi xe đang lăn chậm (vùng 3–7 km/h) và người lái xoay tay lái, chân '
        'BÊN CUA được nhấc lên còn chân bên kia duỗi xuống thêm để xe nghiêng '
        'vào cua; trả lái về giữa thì 2 chân về thế đối xứng. Kiểm tra thêm: '
        'khi đi nhanh hơn (trên 7 km/h) thì không nhấc theo lái nữa.',
    preCondition: [
      'Để mặc định ngưỡng nấc; xe ở chế độ TỰ ĐỘNG, bánh quay được.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Quay bánh giữ tốc độ khoảng 5–6 km/h.',
      '3. Xoay tay lái sang PHẢI khoảng 20–30° và giữ vài giây → xem chân phải '
          'nhấc lên và chân trái duỗi xuống thêm.',
      '4. Bẻ lái mạnh hơn (~36–45°) → xem chân bên cua nhấc tới khoảng 40 mm.',
      '5. Trả lái về giữa → xem 2 chân trở về thế đối xứng.',
      '6. Làm lại với bên TRÁI.',
      '7. Tăng bánh lên trên 7 km/h rồi xoay lái → xác nhận chân KHÔNG nhấc.',
      '8. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Lái phải → nhấc chân PHẢI + đẩy chân TRÁI xuống; lái trái thì ngược '
        'lại. Nhấc nhiều/ít theo góc lái, tối đa khoảng 40 mm. Trả lái → 2 '
        'chân về đối xứng. Trên 7 km/h thì không nhấc theo lái.',
    passCriteria: [
      'Đúng bên (lái trái nhấc trái, lái phải nhấc phải).',
      'Chân bên kia có duỗi xuống thêm; nhấc tối đa khoảng 40 mm.',
      'Trả lái → 2 chân về thế đối xứng.',
      'Trên 7 km/h: bẻ lái không làm nhấc chân.',
    ],
    failCriteria: [
      'Nhấc nhầm bên.',
      'Trả lái rồi mà chân không hạ lại.',
      'Trên 7 km/h vẫn nhấc theo lái.',
    ],
    charts: [kSteerLiftChart, kPositionChart, kSfChart],
  ),
  TestScenario(
    id: 'T05',
    title: 'Phanh gấp (trên bàn) → bỏ qua mức, hạ chân ngay',
    category: TestCategory.bench,
    purpose:
        'Kiểm tra khi xe đang chạy mà dừng đột ngột, máy nhận ra "phanh gấp" '
        'và hạ chân xuống NGAY (không hạ từ từ theo từng mức) để kịp đỡ xe.',
    preCondition: [
      'Để mặc định ngưỡng nấc; xe ở chế độ TỰ ĐỘNG, bánh quay được.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Quay bánh nhanh ~12 km/h.',
      '3. Ghì cho bánh DỪNG đột ngột.',
      '4. Xem chân lao xuống ngay (màn hình trên xe có báo "PHANH").',
      '5. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Máy nhận ra phanh gấp (tốc độ tụt nhanh khi đang dưới ngưỡng hạ); bỏ '
        'qua việc hạ từng mức; chân hạ xuống ngay với lực mạnh nhất rồi dò '
        'chạm đất lại.',
    passCriteria: [
      'Có báo phanh gấp khi tốc độ giảm nhanh.',
      'Chân hạ xuống ngay, không hạ chậm theo từng mức.',
    ],
    failCriteria: [
      'Không nhận ra phanh gấp.',
      'Khi phanh, chân vẫn hạ chậm theo từng mức.',
    ],
    charts: [kSpeedFiltChart, kSfChart, kPositionChart],
  ),

  // ───────────── NHÓM 3: CHẠY THẬT NGOÀI SÂN ─────────────
  TestScenario(
    id: 'T06',
    title: 'Chạy thật: đề-pa và tăng tốc → chân tự thu lên',
    category: TestCategory.onBike,
    purpose:
        'Chạy xe thật ngoài sân: khi tăng tốc dần, chân tự rút lên theo từng '
        'mức, tới khoảng 10 km/h thì nâng hết.',
    preCondition: [
      'Sân rộng, an toàn; ắc-quy đầy.',
      'Để mặc định ngưỡng nấc; người lái để sẵn tay ở công tắc dừng khẩn.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Chạy chậm rồi tăng tốc TỪ TỪ 0 → khoảng 12 km/h.',
      '3. Quan sát chân rút lên theo từng mức; khoảng 10 km/h thì nâng hết.',
      '4. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân tự rút đúng mức theo tốc độ thật; từ khoảng 10 km/h nâng hết và '
        'khóa; chuyển mức êm, không giật.',
    passCriteria: [
      'Chân tự nâng theo tốc độ.',
      'Các mức khớp như khi thử trên bàn.',
      'Không nhấp nhả vì xóc đường.',
    ],
    failCriteria: ['Chân không tự thu.', 'Nhấp nhả mạnh khi chạy.'],
    charts: [kSpeedFiltChart, kSfChart, kPositionChart],
  ),
  TestScenario(
    id: 'T07',
    title: 'Chạy thật: giảm tốc và dừng → chân tự hạ + cân bằng',
    category: TestCategory.onBike,
    purpose:
        'Chạy xe thật: khi giảm tốc, chân hạ xuống theo từng mức (bắt đầu hạ '
        'từ khoảng 14 km/h), tới khoảng 3 km/h thì chống hẳn; khi dừng thì xe '
        'đứng cân bằng.',
    preCondition: ['Sân rộng; để mặc định ngưỡng nấc.'],
    steps: [
      '1. Bấm GHI.',
      '2. Đang chạy ~12 km/h, giảm tốc TỪ TỪ về 0.',
      '3. Chân hạ theo từng mức; khoảng 3 km/h chống hẳn; dừng hẳn thì xe cân '
          'bằng.',
      '4. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân hạ kịp theo đà giảm tốc; khoảng 3 km/h chống hẳn; đoạn cuối dò '
        'chạm đất lại theo địa hình; dừng thì cân bằng.',
    passCriteria: [
      'Chân hạ kịp đà giảm tốc.',
      '10 mm cuối có dò chạm đất lại.',
      'Dừng thì đứng cân bằng ổn định.',
    ],
    failCriteria: ['Chân hạ không kịp.', 'Mất cân bằng khi dừng.'],
    charts: [kSpeedFiltChart, kSfChart, kPositionChart, kBalanceChart],
  ),
  TestScenario(
    id: 'T08',
    title: 'Chạy thật: vừa tăng tốc vừa cua',
    category: TestCategory.onBike,
    purpose:
        'Vừa cua vừa tăng tốc ở tốc độ thấp (trong vùng trợ-cua 3–7 km/h): '
        'chân bên cua nhấc đúng, đồng thời xe vẫn giữ cân bằng.',
    preCondition: [
      'Sân rộng; để mặc định ngưỡng nấc; chạy tốc độ thấp ~4–6 km/h.',
    ],
    steps: [
      '1. Bấm GHI.',
      '2. Chạy ~4–6 km/h, cua sang TRÁI rồi sang PHẢI, đồng thời tăng nhẹ tốc '
          'độ (vẫn dưới 7 km/h).',
      '3. Quan sát chân bên cua nhấc lên và thân xe nghiêng vào cua.',
      '4. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân bên cua nhấc đúng; thân xe giữ cân bằng; an toàn khi vừa cua vừa '
        'tăng tốc trong vùng trợ-cua.',
    passCriteria: [
      'Đúng bên cua.',
      'Thân xe giữ cân bằng ổn.',
      'Không mất thế chống / không đổ.',
    ],
    failCriteria: ['Nhấc nhầm bên.', 'Mất cân bằng khi cua.'],
    charts: [kSpeedFiltChart, kSteerLiftChart, kBalanceChart, kPositionChart],
  ),
  TestScenario(
    id: 'T09',
    title: 'Chạy thật: vừa giảm tốc vừa cua',
    category: TestCategory.onBike,
    purpose:
        'Vừa cua vừa giảm tốc quanh 5–7 km/h — lúc khó: chân vừa muốn hạ theo '
        'tốc độ, vừa muốn nhấc theo lái. Kiểm tra chân xử lý mượt; và khi tụt '
        'qua 3 km/h thì ưu tiên cân bằng, thôi nhấc theo lái.',
    preCondition: ['Sân rộng; để mặc định ngưỡng nấc.'],
    steps: [
      '1. Bấm GHI.',
      '2. Chạy ~5–7 km/h, vào cua rồi GIẢM tốc trong khi vẫn giữ lái.',
      '3. Quan sát chân bên cua và sự cân bằng; khi tốc độ tụt qua 3 km/h xem '
          'chân thôi nhấc và xe chuyển sang chỉ cân bằng.',
      '4. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Chân xử lý mượt giữa "hạ theo tốc độ" và "nhấc theo lái", không giật. '
        'Khi xuống dưới 3 km/h thì ưu tiên cân bằng, không nhấc theo lái nữa.',
    passCriteria: [
      'Chân không giật khi vừa cua vừa giảm tốc.',
      'Dưới 3 km/h: thôi nhấc theo lái, chỉ cân bằng.',
      'Xe giữ cân bằng.',
    ],
    failCriteria: ['Chân giật / hai yêu cầu đánh nhau.', 'Mất cân bằng.'],
    charts: [kSpeedFiltChart, kSteerLiftChart, kBalanceChart, kPositionChart],
  ),
  TestScenario(
    id: 'T10',
    title: 'Chạy thật: phanh gấp',
    category: TestCategory.onBike,
    purpose:
        'Phanh gấp khi đang chạy thật → chân hạ kịp để đỡ xe và xe ổn định khi '
        'dừng.',
    preCondition: ['Sân rộng, an toàn; để mặc định ngưỡng nấc.'],
    steps: [
      '1. Bấm GHI.',
      '2. Chạy ~10–12 km/h.',
      '3. PHANH GẤP về 0.',
      '4. Quan sát chân hạ kịp và xe cân bằng khi dừng.',
      '5. Bấm DỪNG, xuất PDF + CSV.',
    ],
    expected:
        'Máy nhận ra phanh gấp; chân hạ kịp; xe đứng ổn định khi dừng.',
    passCriteria: ['Chân hạ kịp khi phanh gấp.', 'Ổn định khi dừng.'],
    failCriteria: ['Chân không kịp.', 'Đổ / mất cân bằng.'],
    charts: [kSpeedFiltChart, kSfChart, kPositionChart, kBalanceChart],
    subMetrics: [_smBalanceTime],
  ),
];
