class TuningConfig {
  final double kp;
  final double ki;
  final double kd;
  final double vDown;
  final double vUp;
  final double rollMax;
  final double pitchMax;
  final double parkPos;
  final double kRoll;
  final double deadbandMm;
  final int cylMaxPwm;
  final double lockPosL;
  final double lockPosR;
  final int potLMinRaw;
  final int potLMaxRaw;
  final int potRMinRaw;
  final int potRMaxRaw;
  // AUTO — ngưỡng tốc độ NẤC (km/h). Firmware mới append vào CFG (index 18..21); firmware cũ
  // không có → dùng mặc định 3/7/10/14.
  final double standKmh;
  final double liftStartKmh;
  final double liftEndKmh;
  final double lowerStartKmh;
  // AUTO — độ nhạy cua. Firmware mới append vào CFG (index 22..28); firmware cũ
  // không có → dùng mặc định 10/5/1.3/40/0.9/20/12.
  final double steerCenterAngleDeg;
  final double turnAngleDeadDeg;
  final double turnLiftGainMmDeg;
  final double turnLiftMaxMm;
  final double turnPushGainMmDeg;
  final double turnPushMaxMm;
  final double turnAssistMaxKmh;

  const TuningConfig({
    required this.kp,
    required this.ki,
    required this.kd,
    required this.vDown,
    required this.vUp,
    required this.rollMax,
    required this.pitchMax,
    required this.parkPos,
    required this.kRoll,
    required this.deadbandMm,
    required this.cylMaxPwm,
    required this.lockPosL,
    required this.lockPosR,
    required this.potLMinRaw,
    required this.potLMaxRaw,
    required this.potRMinRaw,
    required this.potRMaxRaw,
    required this.standKmh,
    required this.liftStartKmh,
    required this.liftEndKmh,
    required this.lowerStartKmh,
    required this.steerCenterAngleDeg,
    required this.turnAngleDeadDeg,
    required this.turnLiftGainMmDeg,
    required this.turnLiftMaxMm,
    required this.turnPushGainMmDeg,
    required this.turnPushMaxMm,
    required this.turnAssistMaxKmh,
  });

  factory TuningConfig.fromCsv(List<String> p) {
    double f(int i) => i < p.length ? (double.tryParse(p[i]) ?? 0) : 0;
    int n(int i) => i < p.length ? (int.tryParse(p[i]) ?? 0) : 0;
    // Field có thể VẮNG ở firmware cũ → trả về mặc định thay vì 0.
    double fd(int i, double dflt) =>
        i < p.length ? (double.tryParse(p[i]) ?? dflt) : dflt;

    if (p.length < 18 || p[0].trim() != 'CFG') {
      throw const FormatException('Invalid CFG packet');
    }
    return TuningConfig(
      kp: f(1),
      ki: f(2),
      kd: f(3),
      vDown: f(4),
      vUp: f(5),
      rollMax: f(6),
      pitchMax: f(7),
      parkPos: f(8),
      kRoll: f(9),
      deadbandMm: f(10),
      cylMaxPwm: n(11),
      lockPosL: f(12),
      lockPosR: f(13),
      potLMinRaw: n(14),
      potLMaxRaw: n(15),
      potRMinRaw: n(16),
      potRMaxRaw: n(17),
      standKmh: fd(18, 3.0),
      liftStartKmh: fd(19, 7.0),
      liftEndKmh: fd(20, 10.0),
      lowerStartKmh: fd(21, 14.0),
      steerCenterAngleDeg: fd(22, 10.0),
      turnAngleDeadDeg: fd(23, 5.0),
      turnLiftGainMmDeg: fd(24, 1.3),
      turnLiftMaxMm: fd(25, 40.0),
      turnPushGainMmDeg: fd(26, 0.9),
      turnPushMaxMm: fd(27, 20.0),
      turnAssistMaxKmh: fd(28, 12.0),
    );
  }

  String fixed(double value, [int digits = 2]) => value.toStringAsFixed(digits);
}
