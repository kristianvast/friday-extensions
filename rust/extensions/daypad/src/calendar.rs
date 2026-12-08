use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct CivilDate {
    pub year: i32,
    pub month: u32,
    pub day: u32,
}

#[derive(Debug, Clone)]
pub struct DayInfo {
    pub date: CivilDate,
    pub day_key: String,
    pub weekday_name: &'static str,
    pub month_name: &'static str,
    pub is_sunday: bool,
    pub day_of_year: u32,
    pub days_in_year: u32,
    pub week_of_year: u32,
    pub moon_fraction: f64,
    pub moon_phase: &'static str,
    pub month_rows: Vec<[Option<u32>; 7]>,
}

impl CivilDate {
    pub fn today_utc() -> Self {
        let secs = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(0));
        Self::from_unix_days(secs.div_euclid(86_400))
    }

    pub fn from_unix_days(z: i64) -> Self {
        let z = z + 719_468;
        let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
        let doe = z - era * 146_097;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
        let y = yoe + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = y + i64::from(m <= 2);
        Self {
            year: i32::try_from(year).unwrap_or(2026),
            month: u32::try_from(m).unwrap_or(1),
            day: u32::try_from(d).unwrap_or(1),
        }
    }

    pub fn to_unix_days(self) -> i64 {
        let y = i64::from(self.year) - i64::from(self.month <= 2);
        let era = if y >= 0 { y } else { y - 399 } / 400;
        let yoe = y - era * 400;
        let m = i64::from(self.month);
        let d = i64::from(self.day);
        let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        era * 146_097 + doe - 719_468
    }

    #[must_use]
    pub fn add_days(self, delta: i64) -> Self {
        Self::from_unix_days(self.to_unix_days() + delta)
    }

    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        let mut parts = trimmed.split('-');
        let y: i32 = parts.next()?.parse().ok()?;
        let m: u32 = parts.next()?.parse().ok()?;
        let d: u32 = parts.next()?.parse().ok()?;
        if parts.next().is_some() || !(1970..=2199).contains(&y) || !(1..=12).contains(&m) {
            return None;
        }
        let max_d = days_in_month(y, m);
        if !(1..=max_d).contains(&d) {
            return None;
        }
        Some(Self {
            year: y,
            month: m,
            day: d,
        })
    }

    pub fn format_key(self) -> String {
        format!("{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }

    pub fn weekday_monday0(self) -> u32 {
        let dow = (self.to_unix_days() + 3).rem_euclid(7);
        u32::try_from(dow).unwrap_or(0)
    }

    pub fn day_of_year(self) -> u32 {
        let jan1 = Self {
            year: self.year,
            month: 1,
            day: 1,
        };
        let diff = self.to_unix_days() - jan1.to_unix_days() + 1;
        u32::try_from(diff).unwrap_or(1)
    }

    pub fn iso_week(self) -> u32 {
        let dow = self.weekday_monday0() + 1;
        let thursday = self.add_days(4 - i64::from(dow));
        (thursday.day_of_year() - 1) / 7 + 1
    }

    pub fn to_noon_unix_secs(self) -> f64 {
        let secs = self.to_unix_days() * 86_400 + 43_200;
        let Ok(bounded) = i32::try_from(secs / 60) else {
            return 0.0;
        };
        f64::from(bounded) * 60.0
    }
}

pub const fn is_leap_year(year: i32) -> bool {
    (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
}

pub const fn days_in_month(year: i32, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => 30,
    }
}

pub const fn weekday_name(monday0: u32) -> &'static str {
    match monday0 {
        0 => "MONDAY",
        1 => "TUESDAY",
        2 => "WEDNESDAY",
        3 => "THURSDAY",
        4 => "FRIDAY",
        5 => "SATURDAY",
        _ => "SUNDAY",
    }
}

pub const fn month_name(month: u32) -> &'static str {
    match month {
        1 => "JANUARY",
        2 => "FEBRUARY",
        3 => "MARCH",
        4 => "APRIL",
        5 => "MAY",
        6 => "JUNE",
        7 => "JULY",
        8 => "AUGUST",
        9 => "SEPTEMBER",
        10 => "OCTOBER",
        11 => "NOVEMBER",
        _ => "DECEMBER",
    }
}

pub fn moon_phase(date: CivilDate) -> (f64, &'static str) {
    let ref_epoch = 947_182_440.0_f64;
    let synodic_month = 29.530_588_67 * 86_400.0;
    let elapsed = date.to_noon_unix_secs() - ref_epoch;
    let mut frac = (elapsed % synodic_month) / synodic_month;
    if frac < 0.0 {
        frac += 1.0;
    }
    let name = if !(0.0625..0.9375).contains(&frac) {
        "New Moon"
    } else if frac < 0.1875 {
        "Waxing Crescent"
    } else if frac < 0.3125 {
        "First Quarter"
    } else if frac < 0.4375 {
        "Waxing Gibbous"
    } else if frac < 0.5625 {
        "Full Moon"
    } else if frac < 0.6875 {
        "Waning Gibbous"
    } else if frac < 0.8125 {
        "Last Quarter"
    } else {
        "Waning Crescent"
    };
    (frac, name)
}

pub fn build_month_rows(date: CivilDate) -> Vec<[Option<u32>; 7]> {
    let first = CivilDate {
        year: date.year,
        month: date.month,
        day: 1,
    };
    let start_col = usize::try_from(first.weekday_monday0()).unwrap_or(0);
    let total = days_in_month(date.year, date.month);
    let mut rows = Vec::new();
    let mut current = [None; 7];
    let mut col = start_col;
    for day in 1..=total {
        if let Some(slot) = current.get_mut(col) {
            *slot = Some(day);
        }
        col += 1;
        if col == 7 {
            rows.push(current);
            current = [None; 7];
            col = 0;
        }
    }
    if col > 0 {
        rows.push(current);
    }
    rows
}

pub fn info_for(date: CivilDate) -> DayInfo {
    let monday0 = date.weekday_monday0();
    let (frac, moon_name) = moon_phase(date);
    DayInfo {
        date,
        day_key: date.format_key(),
        weekday_name: weekday_name(monday0),
        month_name: month_name(date.month),
        is_sunday: monday0 == 6,
        day_of_year: date.day_of_year(),
        days_in_year: if is_leap_year(date.year) { 366 } else { 365 },
        week_of_year: date.iso_week(),
        moon_fraction: (frac * 1000.0).round() / 1000.0,
        moon_phase: moon_name,
        month_rows: build_month_rows(date),
    }
}
