#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TapLevel {
    Gentle,
    Medium,
    Strong,
    Jab,
    Mega,
}

impl TapLevel {
    pub const ALL: [Self; 5] = [
        Self::Gentle,
        Self::Medium,
        Self::Strong,
        Self::Jab,
        Self::Mega,
    ];

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Gentle => "gentle",
            Self::Medium => "medium",
            Self::Strong => "strong",
            Self::Jab => "jab",
            Self::Mega => "mega",
        }
    }

    #[must_use]
    pub const fn rank(self) -> usize {
        match self {
            Self::Gentle => 0,
            Self::Medium => 1,
            Self::Strong => 2,
            Self::Jab => 3,
            Self::Mega => 4,
        }
    }

    #[must_use]
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "gentle" => Some(Self::Gentle),
            "medium" => Some(Self::Medium),
            "strong" => Some(Self::Strong),
            "jab" => Some(Self::Jab),
            "mega" => Some(Self::Mega),
            _ => None,
        }
    }

    #[must_use]
    pub const fn from_signed_rank(rank: isize) -> Self {
        if rank <= 0 {
            Self::Gentle
        } else if rank == 1 {
            Self::Medium
        } else if rank == 2 {
            Self::Strong
        } else if rank == 3 {
            Self::Jab
        } else {
            Self::Mega
        }
    }

    #[must_use]
    pub const fn tuning(self) -> TapTuning {
        match self {
            Self::Gentle => TapTuning {
                lift: 0.055,
                strike: 0.048,
                settle: 0.17,
                swing: 0.08,
                grow: 0.09,
                press: 0.92,
            },
            Self::Medium => TapTuning {
                lift: 0.065,
                strike: 0.052,
                settle: 0.21,
                swing: 0.13,
                grow: 0.14,
                press: 0.88,
            },
            Self::Strong => TapTuning {
                lift: 0.072,
                strike: 0.056,
                settle: 0.25,
                swing: 0.18,
                grow: 0.19,
                press: 0.84,
            },
            Self::Jab => TapTuning {
                lift: 0.078,
                strike: 0.060,
                settle: 0.30,
                swing: 0.25,
                grow: 0.25,
                press: 0.79,
            },
            Self::Mega => TapTuning {
                lift: 0.085,
                strike: 0.062,
                settle: 0.36,
                swing: 0.32,
                grow: 0.32,
                press: 0.74,
            },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TapTuning {
    pub lift: f64,
    pub strike: f64,
    pub settle: f64,
    pub swing: f64,
    pub grow: f64,
    pub press: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    Idle,
    Lift,
    Strike,
    Settle,
}

#[derive(Debug)]
pub struct TapPhysics {
    phase: Phase,
    level: TapLevel,
    phase_start: f64,
    from_swing: f64,
    from_scale: f64,
    last_click_at: f64,
    streak: usize,
    swing: f64,
    scale: f64,
}

impl Default for TapPhysics {
    fn default() -> Self {
        Self {
            phase: Phase::Idle,
            level: TapLevel::Gentle,
            phase_start: 0.0,
            from_swing: 0.0,
            from_scale: 1.0,
            last_click_at: -10.0,
            streak: 0,
            swing: 0.0,
            scale: 1.0,
        }
    }
}

impl TapPhysics {
    #[must_use]
    pub const fn streak(&self) -> usize {
        self.streak
    }

    #[must_use]
    pub const fn scale(&self) -> f64 {
        self.scale
    }

    pub fn trigger_click(&mut self, now: f64, mood: f64, forced: Option<TapLevel>) -> TapLevel {
        self.streak = if now - self.last_click_at > 0.42 {
            1
        } else {
            self.streak.saturating_add(1)
        };
        self.last_click_at = now;

        let computed = forced.unwrap_or_else(|| {
            let mood_boost: isize = if mood >= 0.85 {
                2
            } else if mood >= 0.55 {
                1
            } else if mood <= 0.15 {
                -1
            } else {
                0
            };
            let base = isize::try_from(self.streak.saturating_sub(1).min(4)).unwrap_or(4);
            TapLevel::from_signed_rank(base.saturating_add(mood_boost))
        });

        self.advance(now);
        self.level = computed;
        self.phase = Phase::Lift;
        self.phase_start = now;
        self.from_swing = self.swing;
        self.from_scale = self.scale;
        computed
    }

    pub fn advance(&mut self, now: f64) {
        let t = self.level.tuning();
        match self.phase {
            Phase::Idle => {
                self.swing = 0.0;
                self.scale = 1.0;
            }
            Phase::Lift => {
                let p = ((now - self.phase_start) / t.lift).clamp(0.0, 1.0);
                let e = 1.0 - (1.0 - p).powi(3);
                self.swing = self.from_swing + (t.swing - self.from_swing) * e;
                self.scale = self.from_scale + ((1.0 + t.grow) - self.from_scale) * e;
                if p >= 1.0 {
                    self.phase = Phase::Strike;
                    self.phase_start += t.lift;
                    self.from_swing = self.swing;
                    self.from_scale = self.scale;
                }
            }
            Phase::Strike => {
                let p = ((now - self.phase_start) / t.strike).clamp(0.0, 1.0);
                let e = p * p;
                self.swing = self.from_swing + (-t.swing * 0.35 - self.from_swing) * e;
                self.scale = self.from_scale + (t.press - self.from_scale) * e;
                if p >= 1.0 {
                    self.phase = Phase::Settle;
                    self.phase_start += t.strike;
                    self.from_swing = self.swing;
                    self.from_scale = t.press;
                }
            }
            Phase::Settle => {
                let p = ((now - self.phase_start) / t.settle).clamp(0.0, 1.0);
                let e = 1.0 - (1.0 - p).powi(3);
                self.swing = self.from_swing * (1.0 - e);
                self.scale = self.from_scale + (1.0 - self.from_scale) * e;
                if p >= 1.0 {
                    self.phase = Phase::Idle;
                    self.swing = 0.0;
                    self.scale = 1.0;
                }
            }
        }
    }

    pub fn reset(&mut self) {
        *self = Self::default();
    }
}
