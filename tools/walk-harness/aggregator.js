// WalkTrackAggregator 的 Node 对照版：和 Sources/WalkTrackAggregator.swift 逐行对应，改一处要同步另一处。
// 纯函数、只依赖算术，样例时间单位是秒。用法见 run-tests.js。
'use strict';

const WALK_CONSTANTS = {
  maxAccuracyM: 40,              // 超过这个精度的定位不参与计算
  smoothingAlpha: 0.4,           // 平滑系数
  anchorRadiusMinM: 15,          // 出圈半径下限
  anchorRadiusMaxM: 40,          // 出圈半径上限
  anchorRadiusAccuracyFactor: 1.2,
  confirmSeconds: 5,             // 出圈后要持续这么久才确认
  vehicleSpeedMps: 6,            // 超过这个速度视为乘车
  vehicleWindowSeconds: 5,       // 判乘车用的短窗口（6 m/s 远高于定位噪声，窗口可以短）
  vehicleMinSeconds: 3,          // 短窗口速度要连续超过 3 秒才算乘车，单次跳点不算
  speedWindowSeconds: 30,        // 速度的取样窗口
  sparseGapSeconds: 60,          // 相邻合格定位超过它算「没有合格定位」
  poorAccuracyShare: 0.30,       // 没有合格定位的时段占比达到它就标 poorAccuracy
  tailMinMeters: 5,              // 收尾时不足这个长度的尾段不补
  stationarySpeedMps: 0.3,       // 移动中窗口速度掉到它以下算停下
  enterMovingSpeedMps: 0.4,      // 停下后要回到它以上才算重新移动（两边不一样，噪声不会让状态来回跳）
  minMovingSeconds: 10,          // 不足 10 秒的「移动」是噪声，算静止
  backdateRadiusM: 5,            // 判定停下之后往前找：离停留点不超过这个距离的移动段并进停留
  minStopSeconds: 30,            // 不足 30 秒的停留不算停留
  histogramBinMps: 0.25,
  maxRoutePoints: 60,
  routeToleranceM: 8,
};

const EARTH_RADIUS_M = 6371008.8;

function distanceM(lat1, lon1, lat2, lon2) {
  const rad = Math.PI / 180;
  const dLat = (lat2 - lat1) * rad;
  const dLon = (lon2 - lon1) * rad;
  const a = Math.sin(dLat / 2) ** 2
    + Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(a)));
}

// 最后一个满足 points[i].t <= target 的下标，没有返回 -1
function lastIndexAtOrBefore(points, target) {
  let low = 0;
  let high = points.length - 1;
  let answer = -1;
  while (low <= high) {
    const mid = (low + high) >> 1;
    if (points[mid].t <= target) { answer = mid; low = mid + 1; } else { high = mid - 1; }
  }
  return answer;
}

function finite(value) {
  return Number.isFinite(value) ? value : 0;
}

function emptyRoute() {
  return { latitude: [], longitude: [], secondOffsets: [], breaks: [] };
}

const STATE_GAP = 0;          // 没有合格定位
const STATE_VEHICLE = 1;      // 乘车路段
const STATE_STATIONARY = 2;   // 静止
const STATE_MOVING = 3;       // 移动

class WalkTrackAggregator {
  constructor(constants = WALK_CONSTANTS) {
    this.c = constants;
    this.points = [];        // 平滑点：{ t, lat, lon, acc, speed, short, vehicle, gap }
    this.anchorIndex = -1;
    this.pendingSince = null;
    this.fastSince = null;
    this.distanceM = 0;
    this.excludedDistanceM = 0;
    this.lastMovementAt = null;
    this.sawVehicle = false;
    this.lastBreakIndex = -1;   // 最近一个断点（没有合格定位或乘车）的下标
  }

  /// 喂一个样本。精度不合格、数值不是有限值、时间没有前进的样本丢弃，返回 false
  add(sample) {
    const c = this.c;
    if (!(sample.accuracy >= 0) || sample.accuracy > c.maxAccuracyM) return false;
    if (!Number.isFinite(sample.time) || !Number.isFinite(sample.latitude) || !Number.isFinite(sample.longitude)) return false;
    const pts = this.points;
    const prev = pts[pts.length - 1];
    if (prev && sample.time <= prev.t) return false;

    const gap = prev !== undefined && (sample.time - prev.t) > c.sparseGapSeconds;
    // 换一段的开始不继承平滑位置：刚乘完车、中间断过，旧位置会把车速或断开的位移带进这一段
    let p;
    if (prev === undefined || gap || prev.vehicle) {
      p = { t: sample.time, lat: sample.latitude, lon: sample.longitude, acc: Math.max(0, sample.accuracy), speed: 0, short: 0, vehicle: false, gap };
    } else {
      p = {
        t: sample.time,
        lat: prev.lat + c.smoothingAlpha * (sample.latitude - prev.lat),
        lon: prev.lon + c.smoothingAlpha * (sample.longitude - prev.lon),
        acc: prev.acc + c.smoothingAlpha * (sample.accuracy - prev.acc),
        speed: 0, short: 0, vehicle: false, gap,
      };
    }
    if (prev) {
      p.speed = this.windowSpeed(p, c.speedWindowSeconds);
      p.short = this.windowSpeed(p, c.vehicleWindowSeconds);
    }
    pts.push(p);
    if (gap) this.lastBreakIndex = pts.length - 1;
    if (!prev) {
      this.anchorIndex = 0;
      return true;
    }
    this.accumulate(p);
    return true;
  }

  /// 过去 windowSeconds 秒的位移 ÷ 窗口长度。窗口起点落在两个样本之间时按时间线性插值，
  /// 否则稀疏采样（停留时 30 秒一个点）会粘在一个很旧的点上。开头不足一个窗口按实际时长。
  /// 窗口不跨过断点：乘车、断开之前的位置不参与
  windowSpeed(p, windowSeconds) {
    const c = this.c;
    const pts = this.points;
    const prev = pts[pts.length - 1];
    const dt = p.t - prev.t;
    if (dt > c.sparseGapSeconds) return 0;
    if (dt > windowSeconds) return distanceM(prev.lat, prev.lon, p.lat, p.lon) / dt;
    const target = p.t - windowSeconds;
    const j = lastIndexAtOrBefore(pts, target);
    const s = Math.max(j, this.lastBreakIndex);
    let startLat;
    let startLon;
    let window;
    if (s < 0) {
      startLat = pts[0].lat;
      startLon = pts[0].lon;
      window = p.t - pts[0].t;
    } else if (s < pts.length - 1) {
      if (s === j) {
        const a = pts[j];
        const b = pts[j + 1];
        const f = (target - a.t) / (b.t - a.t);
        startLat = a.lat + f * (b.lat - a.lat);
        startLon = a.lon + f * (b.lon - a.lon);
        window = windowSeconds;
      } else {
        startLat = pts[s].lat;
        startLon = pts[s].lon;
        window = p.t - pts[s].t;
      }
    } else {
      startLat = prev.lat;
      startLon = prev.lon;
      window = dt;
    }
    return distanceM(startLat, startLon, p.lat, p.lon) / Math.max(window, dt);
  }

  /// 锚点法：出圈、持续 5 秒才确认位移；太快的那段不加距离。
  /// 判乘车看两头：这一段的平均速度，或段里连续 3 秒以上的短窗口速度。
  /// 只看平均速度的话，步行换开车的那一段会被前面的步行拉低，汽车刚起步的二十多秒会记成高速步行
  accumulate(p) {
    const c = this.c;
    const pts = this.points;
    const anchor = pts[this.anchorIndex];
    const d = distanceM(anchor.lat, anchor.lon, p.lat, p.lon);
    const radius = Math.min(c.anchorRadiusMaxM, Math.max(c.anchorRadiusMinM, c.anchorRadiusAccuracyFactor * p.acc));

    if (p.gap) {
      // 中间没有合格定位：这一段的位移照常算，但之后要重新出圈
      const elapsed = Math.max(p.t - anchor.t, 1e-6);
      this.confirm(d, d / elapsed, false);
      return;
    }

    if (p.short > c.vehicleSpeedMps) {
      if (this.fastSince === null) this.fastSince = p.t;
    } else {
      this.fastSince = null;
    }
    const sustainedFast = this.fastSince !== null && (p.t - this.fastSince + (p.t - pts[pts.length - 2].t) >= c.vehicleMinSeconds);

    if (d < radius) {
      this.pendingSince = null;          // 抖出去又回来，不算
      return;
    }
    if (this.pendingSince === null) {
      this.pendingSince = p.t;           // 刚出圈，先记下
      return;
    }
    if (p.t - this.pendingSince < c.confirmSeconds) return;

    const elapsed = Math.max(p.t - anchor.t, 1e-6);
    this.confirm(d, d / elapsed, sustainedFast);
  }

  confirm(meters, speed, sustainedFast) {
    const index = this.points.length - 1;
    if (speed > this.c.vehicleSpeedMps || sustainedFast) {
      this.excludedDistanceM += meters;
      this.sawVehicle = true;
      for (let k = this.anchorIndex + 1; k <= index; k++) this.points[k].vehicle = true;
      this.lastBreakIndex = index;
    } else {
      this.distanceM += meters;
    }
    this.lastMovementAt = this.points[index].t;
    this.anchorIndex = index;
    this.pendingSince = null;
  }

  /// 归类用的速度。每段开头不足一个窗口的部分借用这一段第一个满窗口的点的速度：
  /// 窗口太短时起点那一个点的噪声会被放大，原地不动会被判成移动
  speedAt(i) {
    const c = this.c;
    const pts = this.points;
    let s = i;
    while (s > 0 && !pts[s].gap && !pts[s].vehicle) s--;
    if (pts[i].t - pts[s].t >= c.speedWindowSeconds) return pts[i].speed;
    let k = i + 1;
    while (k < pts.length && !pts[k].gap && !pts[k].vehicle && pts[k].t - pts[s].t < c.speedWindowSeconds) k++;
    if (k >= pts.length || pts[k].gap || pts[k].vehicle) k--;    // 这一段比窗口短，用段里最后一个点
    if (k <= s) return pts[i].speed;
    return pts[k].speed;
  }

  /// 不收尾的当前值，进行中的面板用
  live() {
    const pts = this.points;
    if (pts.length === 0) return { startedAt: null, distanceM: 0, speedMps: 0, lastMovementAt: null, lastSampleAt: null };
    const last = pts[pts.length - 1];
    const tail = this.tail(pts.length - 1);
    return {
      startedAt: pts[0].t,
      distanceM: finite(this.distanceM + (tail.counted ? tail.meters : 0)),
      speedMps: finite(last.gap || last.vehicle ? 0 : this.speedAt(pts.length - 1)),
      lastMovementAt: this.lastMovementAt,
      lastSampleAt: last.t,
    };
  }

  /// 锚点到下标 lastIndex 那个平滑点的直线距离，不足 5 米不补；太快的也不补，记成乘车
  tail(lastIndex) {
    const c = this.c;
    const anchor = this.points[this.anchorIndex];
    const last = this.points[lastIndex];
    const meters = distanceM(anchor.lat, anchor.lon, last.lat, last.lon);
    if (meters < c.tailMinMeters || last.t <= anchor.t) return { counted: false, meters: 0, vehicle: false };
    const speed = Math.max(meters / (last.t - anchor.t), last.short);
    if (speed > c.vehicleSpeedMps) return { counted: false, meters, vehicle: true };
    return { counted: true, meters, vehicle: false };
  }

  /// 每一段间隔的归类和归类时用的速度。下标 i 是「以 i 结尾的那一段」；下标 0 不用
  analyze() {
    const c = this.c;
    const pts = this.points;
    const n = pts.length;
    const state = new Array(n).fill(STATE_GAP);
    const speed = new Array(n).fill(0);
    let moving = false;
    for (let i = 1; i < n; i++) {
      if (pts[i].gap) { state[i] = STATE_GAP; moving = false; continue; }
      if (pts[i].vehicle) { state[i] = STATE_VEHICLE; moving = false; continue; }
      const v = this.speedAt(i);
      speed[i] = v;
      if (moving) {
        if (v < c.stationarySpeedMps) moving = false;
      } else if (v >= c.enterMovingSpeedMps) {
        moving = true;
      }
      state[i] = moving ? STATE_MOVING : STATE_STATIONARY;
    }
    // 不足 10 秒的「移动」是噪声，并进静止；前后两段静止因此接上，算同一次停留
    let i = 1;
    while (i < n) {
      if (state[i] !== STATE_MOVING) { i++; continue; }
      let j = i;
      while (j < n && state[j] === STATE_MOVING) j++;
      if (pts[j - 1].t - pts[i - 1].t < c.minMovingSeconds) {
        for (let k = i; k < j; k++) state[k] = STATE_STATIONARY;
      }
      i = j;
    }
    // 30 秒窗口有记忆：速度要等窗口里的步行都走完才降下来，停下后的二十多秒会被算成移动。
    // 从判定停下的那一刻往前找，离停留点 5 米以内的移动段并进停留
    for (let s = 1; s < n; s++) {
      if (state[s] !== STATE_STATIONARY || state[s - 1] === STATE_STATIONARY) continue;
      let exceeded = false;
      for (let k = s - 1; k >= 1 && state[k] === STATE_MOVING; k--) {
        const far = distanceM(pts[k].lat, pts[k].lon, pts[s].lat, pts[s].lon) > c.backdateRadiusM;
        if (far && exceeded) break;
        state[k] = STATE_STATIONARY;
        exceeded = far;
      }
    }
    return { state, speed };
  }

  classify() {
    return this.analyze().state;
  }

  /// 收尾并输出最终值。endTime 早于最后一个样本时只算到 endTime（裁掉结尾的静止时用）
  finish(endTime) {
    const c = this.c;
    const pts = this.points;
    if (pts.length === 0) {
      return {
        startedAt: null, lastSampleAt: null, lastMovementAt: null, distanceM: 0, excludedDistanceM: 0,
        movingSeconds: 0, lowSeconds: 0, moderatePlusSeconds: 0, stopSeconds: 0, stopCount: 0,
        speedHistogram: [], speedByMinute: [], vehicleMinutes: [], lowQualityShare: 0,
        hasVehicle: false, hasPoorAccuracy: false, route: emptyRoute(),
      };
    }

    let distance = this.distanceM;
    let excluded = this.excludedDistanceM;
    let sawVehicle = this.sawVehicle;
    // endTime 早于最后一个样本时只算到 endTime（裁掉结尾的静止时用）
    const end = Number.isFinite(endTime) ? Math.max(endTime, pts[0].t) : pts[pts.length - 1].t;
    const lastIndex = lastIndexAtOrBefore(pts, end);
    const tail = this.tail(lastIndex);
    if (tail.counted) distance += tail.meters;
    if (tail.vehicle) { excluded += tail.meters; sawVehicle = true; }

    const start = pts[0].t;
    const duration = Math.max(end - start, 0);
    const minuteCount = Math.max(1, Math.ceil(duration / 60));
    const minuteDistance = new Array(minuteCount).fill(0);
    const minuteVehicle = new Array(minuteCount).fill(false);
    const bins = new Map();
    const { state, speed } = this.analyze();
    let lowQuality = 0;
    let stopSeconds = 0;
    let stopCount = 0;
    let stationaryRun = 0;

    const closeRun = () => {
      if (stationaryRun >= c.minStopSeconds) { stopSeconds += stationaryRun; stopCount += 1; }
      stationaryRun = 0;
    };

    for (let i = 1; i <= lastIndex; i++) {
      const a = pts[i - 1];
      const b = pts[i];
      const dt = b.t - a.t;
      if (state[i] === STATE_GAP) { lowQuality += dt; closeRun(); continue; }
      if (state[i] === STATE_VEHICLE) {
        for (let k = Math.floor((a.t - start) / 60); k <= Math.floor((b.t - start) / 60); k++) {
          if (k >= 0 && k < minuteCount) minuteVehicle[k] = true;
        }
        closeRun();
        continue;
      }
      if (state[i] === STATE_MOVING) this.spreadDistance(minuteDistance, a, b, start);
      if (state[i] === STATE_STATIONARY) {
        stationaryRun += dt;
        continue;
      }
      closeRun();
      const bin = Math.floor(speed[i] / c.histogramBinMps);
      bins.set(bin, (bins.get(bin) || 0) + dt);
    }
    closeRun();

    const binCount = bins.size ? Math.max(...bins.keys()) + 1 : 0;
    const speedHistogram = new Array(binCount).fill(0);
    for (const [bin, seconds] of bins) speedHistogram[bin] = Math.round(seconds);
    let moving = 0;
    let low = 0;
    let moderatePlus = 0;
    speedHistogram.forEach((seconds, bin) => {
      moving += seconds;
      if (bin >= 6) moderatePlus += seconds;
      else if (bin >= 1) low += seconds;
    });

    const speedByMinute = [];
    const vehicleMinutes = [];
    for (let k = 0; k < minuteCount; k++) {
      if (minuteVehicle[k]) { speedByMinute.push(0); vehicleMinutes.push(k); continue; }
      const covered = Math.min(60, end - (start + k * 60));
      speedByMinute.push(covered > 0 ? Math.round(finite(minuteDistance[k] / covered) * 10) / 10 : 0);
    }

    return {
      startedAt: start,
      lastSampleAt: pts[lastIndex].t,
      lastMovementAt: this.lastMovementAt,
      distanceM: finite(distance),
      excludedDistanceM: finite(excluded),
      movingSeconds: moving,
      lowSeconds: low,
      moderatePlusSeconds: moderatePlus,
      stopSeconds: finite(stopSeconds),
      stopCount,
      speedHistogram,
      speedByMinute,
      vehicleMinutes,
      lowQualityShare: duration > 0 ? finite(lowQuality / duration) : 0,
      hasVehicle: sawVehicle,
      hasPoorAccuracy: duration > 0 && (lowQuality / duration) >= c.poorAccuracyShare,
      route: this.route(lastIndex),
    };
  }

  /// 一段时间内的位移按时间比例分到它经过的每一分钟
  spreadDistance(minuteDistance, a, b, startTime) {
    const dt = b.t - a.t;
    if (dt <= 0) return;
    const meters = distanceM(a.lat, a.lon, b.lat, b.lon);
    let cursor = a.t;
    while (cursor < b.t - 1e-9) {
      const k = Math.floor((cursor - startTime) / 60);
      const next = Math.min(b.t, startTime + (k + 1) * 60);
      if (k >= 0 && k < minuteDistance.length) minuteDistance[k] += meters * (next - cursor) / dt;
      cursor = next;
    }
  }

  /// 抽稀路线：在没有合格定位或乘车的地方断开，每一段做 Douglas–Peucker，点数仍超上限就把容差翻倍。
  /// 只用下标 lastIndex 以前的点
  route(lastIndex = this.points.length - 1) {
    const c = this.c;
    const pts = this.points;
    if (pts.length === 0) return emptyRoute();
    const pieces = [];
    let current = [];
    for (let i = 0; i <= lastIndex; i++) {
      const p = pts[i];
      if (p.vehicle || p.gap) {
        if (current.length) { pieces.push(current); current = []; }
        continue;
      }
      current.push(p);
    }
    if (current.length) pieces.push(current);

    let tolerance = c.routeToleranceM;
    let kept = [];
    for (;;) {
      kept = [];
      pieces.forEach((piece, pieceIndex) => {
        douglasPeucker(piece, tolerance).forEach((index) => {
          kept.push({ point: piece[index], breakBefore: pieceIndex > 0 && index === 0 });
        });
      });
      if (kept.length <= c.maxRoutePoints || tolerance > 1e6) break;
      tolerance *= 2;
    }

    return {
      latitude: kept.map((k) => k.point.lat),
      longitude: kept.map((k) => k.point.lon),
      secondOffsets: kept.map((k) => k.point.t - pts[0].t),
      breaks: kept.map((k, i) => (k.breakBefore ? i : -1)).filter((i) => i >= 0),
    };
  }
}

/// 返回保留下来的下标（含首尾）。用显式栈，避免长路线递归过深。
/// 首尾重合（绕了一圈回到起点）时基线长度接近 0，改用点到起点的直线距离。
/// 经纬度的差统一按一度约 111 公里换成米，忽略纬度方向上的差别（对容差够用）
function douglasPeucker(points, tolerance) {
  const n = points.length;
  if (n <= 2) return points.map((_, i) => i);
  const keep = new Array(n).fill(false);
  keep[0] = true;
  keep[n - 1] = true;
  const metersPerDegree = EARTH_RADIUS_M * Math.PI / 180;
  const toleranceSquaredM = tolerance * tolerance;
  // 约 1 厘米的平方（经纬度单位），比它还短的基线当作一个点
  const degenerateSquared = 1e-10;
  const stack = [[0, n - 1]];
  while (stack.length) {
    const [start, end] = stack.pop();
    const ax = points[start].lat;
    const ay = points[start].lon;
    const dx = points[end].lat - ax;
    const dy = points[end].lon - ay;
    const lengthSquared = dx * dx + dy * dy;
    let farIndex = -1;
    let farthestM = toleranceSquaredM;
    for (let i = start + 1; i < end; i++) {
      const px = points[i].lat - ax;
      const py = points[i].lon - ay;
      const offsetSquared = (lengthSquared < degenerateSquared)
        ? px * px + py * py
        : ((px * dy - py * dx) ** 2) / lengthSquared;
      const metersSquared = offsetSquared * metersPerDegree * metersPerDegree;
      if (metersSquared > farthestM) { farthestM = metersSquared; farIndex = i; }
    }
    if (farIndex >= 0) {
      keep[farIndex] = true;
      stack.push([start, farIndex]);
      stack.push([farIndex, end]);
    }
  }
  return points.map((_, i) => i).filter((i) => keep[i]);
}

/// 直方图里 10 秒格速度的第 95 百分位：峰值速度
function peakSpeedMps(speedHistogram, binMps = WALK_CONSTANTS.histogramBinMps) {
  const total = speedHistogram.reduce((a, b) => a + b, 0);
  if (total <= 0) return 0;
  let cumulative = 0;
  for (let bin = 0; bin < speedHistogram.length; bin++) {
    cumulative += speedHistogram[bin];
    if (cumulative * 100 > total * 95) return (bin + 0.5) * binMps;
  }
  return 0;
}

/// 后半程变慢：去掉乘车路段的分钟后，后三分之一分钟的均速 ÷ 前三分之一 ≤ 0.7。
/// 分钟太少（不足 3 个）不判
function slowedLater(speedByMinute, vehicleMinutes, ratio = 0.7) {
  const vehicle = new Set(vehicleMinutes || []);
  const minutes = speedByMinute.filter((_, i) => !vehicle.has(i));
  if (minutes.length < 3) return false;
  const third = Math.max(1, Math.floor(minutes.length / 3));
  const head = minutes.slice(0, third);
  const tail = minutes.slice(-third);
  const mean = (arr) => arr.reduce((a, b) => a + b, 0) / arr.length;
  return mean(tail) <= mean(head) * ratio;
}

module.exports = {
  WALK_CONSTANTS,
  EARTH_RADIUS_M,
  distanceM,
  WalkTrackAggregator,
  douglasPeucker,
  peakSpeedMps,
  slowedLater,
};
