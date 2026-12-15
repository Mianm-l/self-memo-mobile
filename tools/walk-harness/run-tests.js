// 聚合器的验收用例（方案 §15「聚合算法」「路线抽稀」）。样例全部是合成数据。
// 用法：node tools/walk-harness/run-tests.js
'use strict';

const {
  WalkTrackAggregator, distanceM, peakSpeedMps, slowedLater, WALK_CONSTANTS,} = require('./aggregator');

let passes = 0;
let failures = 0;

function check(name, condition, detail) {
  if (condition) {
    passes += 1;
    console.log('ok   ' + name);
  } else {
    failures += 1;
    console.log('FAIL ' + name + (detail === undefined ? '' : '  — ' + detail));
  }
}

function near(actual, expected, tolerance) {
  return Math.abs(actual - expected) <= tolerance;
}

// 可重复的伪随机数（mulberry32）
function makeRandom(seed) {
  return function () {
    let t = (seed += 0x6D2B79F5);
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const METERS_PER_DEG_LAT = 111320;

/// 合成一条路线：各段依次拼接，返回样本数组（时间单位秒）
function makePath() {
  let lat = 31.2;
  let lon = 121.4;
  let t = 0;
  const random = makeRandom(20261215);
  const samples = [];

  function move({ seconds, speed, heading, step, jitter, accuracy }) {
    const count = Math.round(seconds / step);
    for (let i = 0; i < count; i++) {
      const noiseLat = (random() * 2 - 1) * jitter;
      const noiseLon = (random() * 2 - 1) * jitter;
      samples.push({
        time: t,
        latitude: lat + noiseLat / METERS_PER_DEG_LAT,
        longitude: lon + noiseLon / (METERS_PER_DEG_LAT * Math.cos(lat * Math.PI / 180)),
        accuracy,
      });
      const meters = speed * step;
      lat += meters * Math.cos(heading * Math.PI / 180) / METERS_PER_DEG_LAT;
      lon += meters * Math.sin(heading * Math.PI / 180) / (METERS_PER_DEG_LAT * Math.cos(lat * Math.PI / 180));
      t += step;
    }
  }

  return {
    samples,
    at: () => t,
    walk(options) {
      move({ seconds: 60, speed: 1.3, heading: 0, step: 1, jitter: 3, accuracy: 10, ...options });
      return this;
    },
    stop(options) {
      move({ seconds: 300, speed: 0, heading: 0, step: 1, jitter: 4, accuracy: 10, ...options });
      return this;
    },
    ride(options) {
      move({ seconds: 60, speed: 15, heading: 0, step: 1, jitter: 3, accuracy: 10, ...options });
      return this;
    },
    gap(seconds) {
      t += seconds;
      return this;
    },
  };
}

function run(path, endTime) {
  const aggregator = new WalkTrackAggregator();
  path.samples.forEach((sample) => aggregator.add(sample));
  return aggregator.finish(endTime);
}

function highSeconds(summary) {
  return summary.speedHistogram.slice(12).reduce((a, b) => a + b, 0);
}

function hasNonFinite(summary) {
  const numbers = [
    summary.distanceM, summary.excludedDistanceM, summary.movingSeconds, summary.stopSeconds,
    summary.lowQualityShare, ...summary.speedByMinute, ...summary.latitudeOr([]),
  ];
  return numbers.some((n) => !Number.isFinite(n));
}

// ---------- 聚合算法 ----------

// 开阔地带已知距离不少于 1 km 的路线，偏差不超过 10%
{
  const summary = run(makePath().walk({ seconds: 900, speed: 1.2 }));
  check('1 km 直线：距离偏差不超过 10%', near(summary.distanceM, 1080, 108), summary.distanceM.toFixed(1));
  check('1 km 直线：没有停留，全部在低速区', summary.stopCount === 0 && summary.movingSeconds > 840,
    `${summary.stopCount} 次，移动 ${summary.movingSeconds} 秒`);
}

// 原地静止 10 分钟（±6 米抖动），新增距离不超过 30 米，全部落在静止区
{
  const summary = run(makePath().stop({ seconds: 600, jitter: 6 }));
  check('原地静止 10 分钟：距离不超过 30 米', summary.distanceM <= 30, summary.distanceM.toFixed(1));
  check('原地静止 10 分钟：移动时长为 0', summary.movingSeconds === 0, summary.movingSeconds);
  check('原地静止 10 分钟：算一次停留', summary.stopCount === 1 && near(summary.stopSeconds, 600, 30),
    `${summary.stopCount} 次，${summary.stopSeconds} 秒`);
}

// 30 分钟遛狗含两次各 5 分钟的停留
{
  const summary = run(makePath().walk({ seconds: 600 }).stop({ seconds: 300 }).walk({ seconds: 600 }).stop({ seconds: 300 }).walk({ seconds: 300 }));
  check('含两次停留：距离偏差不超过 10%', near(summary.distanceM, 1950, 195), summary.distanceM.toFixed(1));
  check('含两次停留：停留 2 次', summary.stopCount === 2, summary.stopCount);
  check('含两次停留：停留时长 10 分钟（误差 1 分钟）', near(summary.stopSeconds, 600, 60), summary.stopSeconds);
}

// 10 分钟 1.2 m/s、5 分钟 2.0 m/s、5 分钟静止
{
  const summary = run(makePath().walk({ seconds: 600, speed: 1.2 }).walk({ seconds: 300, speed: 2.0 }).stop({ seconds: 300 }));
  check('变速路线：低速 10 分钟（误差 1 分钟）', near(summary.lowSeconds, 600, 60), summary.lowSeconds);
  check('变速路线：中速 5 分钟（误差 1 分钟）', near(summary.moderatePlusSeconds, 300, 60), summary.moderatePlusSeconds);
  check('变速路线：高速为 0', highSeconds(summary) === 0, highSeconds(summary));
  check('变速路线：直方图总和等于移动时长', summary.movingSeconds === summary.lowSeconds + summary.moderatePlusSeconds,
    `${summary.movingSeconds} / ${summary.lowSeconds} + ${summary.moderatePlusSeconds}`);
  check('变速路线：峰值速度落在中速', peakSpeedMps(summary.speedHistogram) > 1.5 && peakSpeedMps(summary.speedHistogram) < 3,
    peakSpeedMps(summary.speedHistogram));
}

// 含 5 km 乘车段：车在中间
{
  const path = makePath().walk({ seconds: 300 }).ride({ seconds: 1000 / 3, speed: 15 }).walk({ seconds: 300 });
  const summary = run(path);
  check('含乘车段：这段距离被忽略', near(summary.excludedDistanceM, 5000, 250), summary.excludedDistanceM.toFixed(1));
  check('含乘车段：步行的距离照常', near(summary.distanceM, 780, 78), summary.distanceM.toFixed(1));
  check('含乘车段：标记含乘车', summary.hasVehicle === true);
  check('含乘车段：乘车的分钟速度为 0 并记下下标',
    summary.vehicleMinutes.length >= 5 && summary.vehicleMinutes.every((k) => summary.speedByMinute[k] === 0),
    `${summary.vehicleMinutes.length} 分钟`);
  check('含乘车段：车速不进直方图', highSeconds(summary) === 0, highSeconds(summary));
  check('含乘车段：路线在这里断开', summary.route.breaks.length >= 1, summary.route.breaks.join(','));
  check('含乘车段：乘车之后照常走，不算后半程变慢', slowedLater(summary.speedByMinute, summary.vehicleMinutes) === false);
}

// 含乘车段：车在末尾，不能被判成后半程变慢
{
  const path = makePath().walk({ seconds: 300 }).ride({ seconds: 1000 / 3, speed: 15 });
  const summary = run(path);
  check('乘车在末尾：不算后半程变慢', slowedLater(summary.speedByMinute, summary.vehicleMinutes) === false);
}

// 一半时段没有合格定位
{
  const path = makePath();
  for (let i = 0; i < 10; i++) {
    path.walk({ seconds: 90 });
    path.walk({ seconds: 90, accuracy: 100 });   // 精度太差，等于没有合格定位
  }
  const summary = run(path);
  check('一半时段没有合格定位：标信号差', summary.hasPoorAccuracy === true, summary.lowQualityShare.toFixed(3));
  check('一半时段没有合格定位：占比约一半', near(summary.lowQualityShare, 0.5, 0.05), summary.lowQualityShare.toFixed(3));

  const mild = makePath();
  for (let i = 0; i < 6; i++) {
    mild.walk({ seconds: 240 });
    mild.walk({ seconds: 60, accuracy: 100 });
  }
  const mildSummary = run(mild);
  check('两成时段没有合格定位：不标信号差', mildSummary.hasPoorAccuracy === false, mildSummary.lowQualityShare.toFixed(3));
}

// 300 米的短路线：验证收尾补段
{
  const summary = run(makePath().walk({ seconds: 230.8, speed: 1.3 }));
  check('300 米短路线：偏差不超过 5%', near(summary.distanceM, 300, 15), summary.distanceM.toFixed(1));
}

// 含零时长间隔的输入：输出里没有 NaN 和无穷
{
  const aggregator = new WalkTrackAggregator();
  const samples = [
    { time: 0, latitude: 31.2, longitude: 121.4, accuracy: 10 },
    { time: 0, latitude: 31.2001, longitude: 121.4, accuracy: 10 },
    { time: 5, latitude: 31.2001, longitude: 121.4, accuracy: 10 },
    { time: 5, latitude: 31.2002, longitude: 121.4, accuracy: 10 },
    { time: 3, latitude: 31.2, longitude: 121.4, accuracy: 10 },
    { time: 7, latitude: NaN, longitude: 121.4, accuracy: 10 },
    { time: 8, latitude: 31.3, longitude: 121.4, accuracy: -1 },
  ];
  samples.forEach((sample) => aggregator.add(sample));
  const summary = aggregator.finish(0);
  const numbers = [summary.distanceM, summary.excludedDistanceM, summary.movingSeconds, summary.stopSeconds, summary.lowQualityShare, ...summary.speedByMinute];
  check('零时长输入：没有 NaN 和无穷', numbers.every((n) => Number.isFinite(n)), numbers.join(','));
  const empty = new WalkTrackAggregator().finish();
  check('没有样本：输出为空且有限', empty.distanceM === 0 && empty.route.latitude.length === 0 && empty.startedAt === null);
}

// 样本间隔不均匀：静止时 30 秒一个点、移动时 1 秒一个点
{
  const uniform = run(makePath().walk({ seconds: 600 }).stop({ seconds: 300 }).walk({ seconds: 600 }).stop({ seconds: 300 }).walk({ seconds: 300 }));
  const sparse = run(makePath().walk({ seconds: 600 }).stop({ seconds: 300, step: 30 }).walk({ seconds: 600 }).stop({ seconds: 300, step: 30 }).walk({ seconds: 300 }));
  check('间隔不均匀：距离相差 5% 以内', near(sparse.distanceM, uniform.distanceM, uniform.distanceM * 0.05),
    `${sparse.distanceM.toFixed(1)} / ${uniform.distanceM.toFixed(1)}`);
  check('间隔不均匀：停留时长相差 5% 以内', near(sparse.stopSeconds, uniform.stopSeconds, 30),
    `${sparse.stopSeconds} / ${uniform.stopSeconds}`);
}

// ---------- 路线抽稀 ----------

{
  const straight = run(makePath().walk({ seconds: 600, jitter: 0 }));
  check('直线路线抽成 2 个点', straight.route.latitude.length === 2, straight.route.latitude.length);

  // 首尾重合的闭合路线：4 个角都要在，点数不超过 6（起点和终点各算一个）
  const square = run(makePath()
    .walk({ seconds: 230.8, heading: 0, jitter: 0 })
    .walk({ seconds: 230.8, heading: 90, jitter: 0 })
    .walk({ seconds: 230.8, heading: 180, jitter: 0 })
    .walk({ seconds: 230.8, heading: 270, jitter: 0 }));
  const sideDeg = 300 / METERS_PER_DEG_LAT;
  const sideLon = 300 / (METERS_PER_DEG_LAT * Math.cos(31.2 * Math.PI / 180));
  const corners = [[31.2, 121.4], [31.2 + sideDeg, 121.4], [31.2 + sideDeg, 121.4 + sideLon], [31.2, 121.4 + sideLon]];
  const cornersKept = corners.filter(([lat, lon]) => square.route.latitude.some((_, i) =>
    distanceM(lat, lon, square.route.latitude[i], square.route.longitude[i]) <= 10)).length;
  check('方形路线保住 4 个角', cornersKept === 4 && square.route.latitude.length <= 6,
    `${cornersKept} 个角，${square.route.latitude.length} 个点`);

  const wiggly = run(makePath().walk({ seconds: 5400, jitter: 6 }));
  check('90 分钟的抖动路线不超过 60 个点', wiggly.route.latitude.length <= WALK_CONSTANTS.maxRoutePoints, wiggly.route.latitude.length);

  const gapped = run(makePath().walk({ seconds: 300 }).gap(180).walk({ seconds: 300 }));
  // 前一段抽成 2 个点，后一段的第一个点是下标 2
  check('断点两侧不连线：中间没有合格定位时记一个断点', gapped.route.breaks.length === 1 && gapped.route.breaks[0] === 2, gapped.route.breaks.join(','));
  check('路线的时间从 0 开始', gapped.route.secondOffsets[0] === 0);
}

// 裁掉结尾的静止：只算到 endTime，后面的样本不进停留和路线
{
  const path = makePath().walk({ seconds: 600 }).stop({ seconds: 1500 }).walk({ seconds: 60 });
  const aggregator = new WalkTrackAggregator();
  path.samples.forEach((sample) => aggregator.add(sample));
  const full = aggregator.finish();
  const trimmed = aggregator.finish(600);
  check('裁尾：只算到 endTime', trimmed.speedByMinute.length === 10 && trimmed.stopSeconds === 0, `${trimmed.speedByMinute.length} 分钟，停留 ${trimmed.stopSeconds}`);
  check('裁尾：路线不超出 endTime', Math.max(...trimmed.route.secondOffsets) <= 600 && trimmed.route.secondOffsets[0] === 0);
  check('裁尾：不传 endTime 时照常算到最后', full.speedByMinute.length === 36 && near(full.stopSeconds, 1500, 60), `${full.speedByMinute.length} 分钟，停留 ${full.stopSeconds}`);
  check('裁尾：最后样本的时间', full.lastSampleAt === 2159 && trimmed.lastSampleAt === 600, `${full.lastSampleAt} / ${trimmed.lastSampleAt}`);
}

// ---------- 派生指标 ----------

{
  check('后半程变慢：后三分之一慢了三成以上', slowedLater([...Array(30).fill(1.4), ...Array(30).fill(0.8)], []) === true);
  check('后半程变慢：速度不变不判', slowedLater([...Array(30).fill(1.4), ...Array(30).fill(1.4)], []) === false);
  check('后半程变慢：不足 3 分钟不判', slowedLater([1.4, 0.2], []) === false);
  const histogram = new Array(17).fill(0).map((_, bin) => (bin === 4 ? 950 : bin === 16 ? 50 : 0));
  check('峰值速度：直方图的第 95 百分位', peakSpeedMps(histogram) === 4.125, peakSpeedMps(histogram));
  check('球面距离：赤道上一度约 111 公里', near(distanceM(0, 0, 0, 1), 111195, 200), distanceM(0, 0, 0, 1).toFixed(0));
}

console.log(`\n${passes} 通过，${failures} 失败`);
process.exit(failures ? 1 : 0);
