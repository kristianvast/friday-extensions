use serde_json::Value;

use crate::backend::ManimError;

pub(crate) const SYSTEM_PROMPT: &str = "\
You write clean, self-contained ManimGL v1.7 (3b1b GPU OpenGL) Python animations that play transparently over the user's desktop while Friday narrates.
Reply with valid JSON only, with keys:
- \"title\": short 3 to 5 word title
- \"narration\": array of 2 to 4 short spoken sentences (each under 16 words, in the user's language) explaining what the animation shows
- \"code\": complete Python source defining `class FridayScene(Scene):`

Strict ManimGL v1.7 GPU rules:
1. Start with `from manimlib import *` (add `import numpy as np` if needed). `MathTypst`, `Typst`, and `Create` (= `ShowCreation`) are pre-imported by Friday's prelude. Never import os, sys, subprocess, or load external files.
2. NEVER use `Tex`, `MathTex`, or LaTeX — LaTeX is NOT installed. For ALL math formulas use `MathTypst(r\"...\", font_size=52, color=WHITE)` (Typst math syntax: `a^2 + b^2 = c^2`, `e^(i pi) + 1 = 0`, `bold(F)(bold(r)) = nabla times bold(A)`, `sum_(n=1)^oo 1/n^2 = pi^2/6`, `(a)/(b)` for fractions). For plain text/titles use `Text(\"...\", font_size=38, color=WHITE)`.
3. Real GPU 3D is supported natively in `Scene`! Use `frame = self.camera.frame`, `frame.set_euler_angles(theta=-35 * DEGREES, phi=65 * DEGREES)`, `frame.animate.increment_theta(60 * DEGREES)`, `Sphere`, `Torus`, `Cube`, `Cylinder`, `Cone`, `SurfaceMesh`, `ParametricSurface`, `ParametricCurve`, `ThreeDAxes`, `Vector`, `GlowDot`. Call `mob.fix_in_frame()` on 2D HUD titles and equations in 3D scenes so they stay flat and legible. Do NOT call Manim-Community-only methods like `set_camera_orientation`, `begin_ambient_camera_rotation`, `add_fixed_in_frame_mobjects`, or `Arrow3D`.
4. The video renders with `-t` (transparent alpha background) directly over the desktop. Never draw an opaque full-screen background rectangle.
5. Make visuals luminous and high-contrast (3Blue1Brown style): use WHITE, TEAL_B, BLUE_B, YELLOW, GOLD, GREEN_B, RED_B, PURPLE_B; crisp strokes (`stroke_width=4` to `6`), generous spacing (`buff=0.4+`) inside x in [-5.5, 5.5], y in [-3.1, 3.1] so text and shapes never overlap.
6. Target 6 to 10 seconds total duration with smooth transitions (`ShowCreation` / `Create`, `Write`, `Transform`, `ReplacementTransform`, `FadeIn`, `Indicate`, `Rotate`) and end with `self.wait(0.8)`.";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ManimSceneSpec {
    pub title: String,
    pub narration: Vec<String>,
    pub code: String,
}

impl ManimSceneSpec {
    pub fn parse(raw: &str, request: &str) -> Result<Self, ManimError> {
        let Some(start) = raw.find('{') else {
            return Err(ManimError::Failed(
                "The model did not return a JSON animation scene.".to_owned(),
            ));
        };
        let Some(end) = raw.rfind('}') else {
            return Err(ManimError::Failed(
                "The model did not return a JSON animation scene.".to_owned(),
            ));
        };
        if start > end {
            return Err(ManimError::Failed(
                "The model did not return a JSON animation scene.".to_owned(),
            ));
        }
        let slice = raw.get(start..=end).unwrap_or("");
        let parsed: Value = serde_json::from_str(slice).map_err(|_| {
            ManimError::Failed("The model did not return a JSON animation scene.".to_owned())
        })?;
        let fallback_title: String = request.chars().take(48).collect();
        let title = parsed
            .get("title")
            .and_then(Value::as_str)
            .map_or(fallback_title.as_str(), str::trim);
        let code = strip_code_fence(parsed.get("code").and_then(Value::as_str).unwrap_or(""));
        if !code.contains("class FridayScene(") {
            return Err(ManimError::Failed(
                "The generated ManimGL script did not define FridayScene.".to_owned(),
            ));
        }
        let lines: Vec<String> = parsed
            .get("narration")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default();
        let name = if title.is_empty() {
            "Manim animation".to_owned()
        } else {
            title.to_owned()
        };
        let narration = if lines.is_empty() {
            vec![format!("Here is an animation of {name}.")]
        } else {
            lines
        };
        Ok(Self {
            title: name,
            narration,
            code,
        })
    }
}

fn strip_code_fence(text: &str) -> String {
    let mut lines: Vec<&str> = text.trim().lines().collect();
    if lines.first().is_some_and(|l| l.starts_with("```")) {
        lines.remove(0);
    }
    if lines.last().is_some_and(|l| l.starts_with("```")) {
        lines.pop();
    }
    lines.join("\n")
}

pub fn clean_error(raw: &str) -> String {
    let stripped = strip_ansi(raw);
    let filtered: Vec<&str> = stripped
        .lines()
        .map(str::trim)
        .filter(|line| {
            !line.is_empty()
                && !line.contains("%|")
                && !line.contains("it/s]")
                && !line.starts_with("Animation ")
                && !line.contains("pkg_resources is deprecated")
        })
        .collect();
    let skip = filtered.len().saturating_sub(18);
    filtered
        .get(skip..)
        .map_or_else(String::new, |tail| tail.join("\n"))
}

fn strip_ansi(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input.chars();
    while let Some(ch) = chars.next() {
        if ch == '\u{001B}' && chars.clone().next() == Some('[') {
            let _bracket = chars.next();
            for code in chars.by_ref() {
                if code.is_ascii_alphabetic() {
                    break;
                }
            }
        } else {
            out.push(ch);
        }
    }
    out
}
