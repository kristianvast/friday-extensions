use std::fmt::{self, Write as _};
use std::fs;
use std::path::Path;

use crate::calendar::DayInfo;
use crate::friday_context::DayAgenda;

#[derive(Debug, Clone, Copy)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "render options mirror Daypad display flags"
)]
pub struct RenderOptions {
    pub is_today: bool,
    pub dark: bool,
    pub show_cover: bool,
    pub show_agenda: bool,
}

struct Palette {
    board_top: &'static str,
    board_bot: &'static str,
    paper_top: &'static str,
    paper_bot: &'static str,
    ink: &'static str,
    muted: &'static str,
    accent: &'static str,
    pen: &'static str,
    mint: &'static str,
}

impl Palette {
    const fn for_mode(dark: bool) -> Self {
        if dark {
            Self {
                board_top: "#252933",
                board_bot: "#15181F",
                paper_top: "#363432",
                paper_bot: "#2B2927",
                ink: "#ECE5D5",
                muted: "#A09A8E",
                accent: "#E65B4C",
                pen: "#F2685A",
                mint: "#5EEAD4",
            }
        } else {
            Self {
                board_top: "#3A4358",
                board_bot: "#262C3B",
                paper_top: "#F8F3E7",
                paper_bot: "#ECE4D1",
                ink: "#2B2723",
                muted: "#6B655D",
                accent: "#C8372D",
                pen: "#CF2F27",
                mint: "#0F766E",
            }
        }
    }
}

fn escape_xml(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            other => out.push(other),
        }
    }
    out
}

fn append_cover(svg: &mut String, p: &Palette) -> fmt::Result {
    writeln!(
        svg,
        r#"  <text x="66" y="80" font-family="Futura, sans-serif" font-size="11.5" letter-spacing="2" fill="{accent}">DAYPAD</text>
  <text x="310" y="80" text-anchor="end" font-family="Futura, sans-serif" font-size="10.5" letter-spacing="1.8" fill="{mint}">FRIDAY</text>
  <line x1="66" y1="88" x2="310" y2="88" stroke="{ink}" stroke-width="1.5"/>
  <text x="66" y="122" font-family="Georgia, serif" font-weight="bold" font-size="22" fill="{ink}">How It Works</text>
  <text x="66" y="160" font-family="Futura, sans-serif" font-size="11.5" fill="{ink}">Drag up — Next day</text>
  <text x="66" y="192" font-family="Futura, sans-serif" font-size="11.5" fill="{ink}">Drag down — Previous day</text>
  <text x="66" y="224" font-family="Futura, sans-serif" font-size="11.5" fill="{ink}">Pull sideways — Tear the page off</text>
  <text x="66" y="256" font-family="Futura, sans-serif" font-size="11.5" fill="{ink}">Double click — Back to today</text>
  <text x="188" y="388" text-anchor="middle" font-family="cursive" font-size="13" fill="{pen}">Turn or tear this page to begin</text>"#,
        accent = p.accent,
        mint = p.mint,
        ink = p.ink,
        pen = p.pen,
    )
}

fn append_agenda(svg: &mut String, agenda: &DayAgenda, p: &Palette) -> fmt::Result {
    let mut y = 326_u32;
    for ev in agenda.events.iter().take(2) {
        writeln!(
            svg,
            "  <text x=\"66\" y=\"{y}\" font-family=\"Futura, sans-serif\" font-size=\"8.5\" fill=\"{}\">● {} {}</text>",
            p.mint,
            escape_xml(&ev.time),
            escape_xml(&ev.title),
        )?;
        y += 14;
    }
    for rem in agenda.reminders.iter().take(2) {
        writeln!(
            svg,
            "  <text x=\"66\" y=\"{y}\" font-family=\"Futura, sans-serif\" font-size=\"8.5\" fill=\"{}\">○ {} {}</text>",
            p.pen,
            escape_xml(&rem.time),
            escape_xml(&rem.text),
        )?;
        y += 14;
    }
    if let Some(ref note) = agenda.note
        && !note.is_empty()
        && y <= 398
    {
        writeln!(
            svg,
            "  <text x=\"66\" y=\"{y}\" font-family=\"cursive\" font-size=\"10\" fill=\"{}\">✎ {}</text>",
            p.pen,
            escape_xml(note),
        )?;
        y += 14;
    }
    if let Some(ref brief) = agenda.morning_brief
        && !brief.is_empty()
        && y <= 402
    {
        let snippet: String = brief.chars().take(42).collect();
        writeln!(
            svg,
            "  <text x=\"66\" y=\"{y}\" font-family=\"Futura, sans-serif\" font-size=\"8\" fill=\"{}\">Brief: {}</text>",
            p.muted,
            escape_xml(&snippet),
        )?;
        y += 13;
    }
    if let Some(ref gem) = agenda.saved_item
        && y <= 404
    {
        let title: String = gem.title.chars().take(28).collect();
        writeln!(
            svg,
            "  <text x=\"66\" y=\"{y}\" font-family=\"Futura, sans-serif\" font-size=\"8\" fill=\"{}\">Saved [{}]: {}</text>",
            p.mint,
            escape_xml(&gem.collection),
            escape_xml(&title),
        )?;
    }
    Ok(())
}

fn write_svg(
    svg: &mut String,
    info: &DayInfo,
    agenda: &DayAgenda,
    opts: RenderOptions,
) -> fmt::Result {
    let p = Palette::for_mode(opts.dark);
    let header_color = if info.is_sunday { p.accent } else { p.ink };

    writeln!(
        svg,
        r##"<svg xmlns="http://www.w3.org/2000/svg" width="376" height="468" viewBox="0 0 376 468">
  <defs>
    <linearGradient id="board" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{board_top}"/><stop offset="100%" stop-color="{board_bot}"/>
    </linearGradient>
    <linearGradient id="paper" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{paper_top}"/><stop offset="100%" stop-color="{paper_bot}"/>
    </linearGradient>
    <linearGradient id="brass" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#8F6B29"/><stop offset="35%" stop-color="#FAE8A6"/>
      <stop offset="68%" stop-color="#CCA145"/><stop offset="100%" stop-color="#70521C"/>
    </linearGradient>
  </defs>
  <rect x="30" y="20" width="316" height="418" rx="12" fill="url(#board)"/>
  <rect x="46" y="34" width="284" height="384" fill="#D3C8AE" opacity="0.5"/>
  <rect x="46" y="30" width="284" height="384" fill="url(#paper)"/>
  <circle cx="109.1" cy="46" r="6.2" fill="{board_top}" stroke="#00000033" stroke-width="1"/>
  <circle cx="266.9" cy="46" r="6.2" fill="{board_top}" stroke="#00000033" stroke-width="1"/>
  <rect x="103.9" y="12" width="10.4" height="37" rx="5.2" fill="url(#brass)"/>
  <rect x="261.7" y="12" width="10.4" height="37" rx="5.2" fill="url(#brass)"/>"##,
        board_top = p.board_top,
        board_bot = p.board_bot,
        paper_top = p.paper_top,
        paper_bot = p.paper_bot,
    )?;

    if opts.show_cover {
        append_cover(svg, &p)?;
    } else {
        writeln!(
            svg,
            r#"  <text x="66" y="78" font-family="Futura, sans-serif" font-size="11.5" letter-spacing="2" fill="{header_color}">{month}</text>
  <text x="310" y="78" text-anchor="end" font-family="Futura, sans-serif" font-size="11.5" letter-spacing="1.5" fill="{muted}">{year}</text>
  <line x1="66" y1="86" x2="310" y2="86" stroke="{header_color}" stroke-width="1.5"/>
  <line x1="66" y1="89" x2="310" y2="89" stroke="{header_color}" stroke-width="0.6" opacity="0.7"/>
  <text x="188" y="108" text-anchor="middle" font-family="Futura, sans-serif" font-size="11.5" letter-spacing="2.4" fill="{header_color}">{weekday}</text>
  <text x="188" y="216" text-anchor="middle" font-family="Georgia, serif" font-weight="bold" font-size="112" fill="{header_color}">{day}</text>
  <line x1="66" y1="232" x2="310" y2="232" stroke="{muted}" stroke-width="0.6" opacity="0.4"/>
  <text x="310" y="254" text-anchor="end" font-family="Futura, sans-serif" font-size="8.5" fill="{muted}">{moon}</text>
  <text x="310" y="268" text-anchor="end" font-family="Futura, sans-serif" font-size="8.5" fill="{muted}">Day {doy}/{diy}</text>
  <text x="310" y="282" text-anchor="end" font-family="Futura, sans-serif" font-size="8.5" fill="{muted}">Wk {wk}</text>"#,
            muted = p.muted,
            month = escape_xml(info.month_name),
            year = info.date.year,
            weekday = escape_xml(info.weekday_name),
            day = info.date.day,
            moon = escape_xml(info.moon_phase),
            doy = info.day_of_year,
            diy = info.days_in_year,
            wk = info.week_of_year,
        )?;
        if opts.is_today {
            writeln!(
                svg,
                "  <text x=\"205\" y=\"268\" text-anchor=\"middle\" font-family=\"cursive\" font-size=\"14\" fill=\"{}\" transform=\"rotate(-3 205 268)\">Today</text>",
                p.pen
            )?;
        }
        if opts.show_agenda {
            append_agenda(svg, agenda, &p)?;
        }
    }

    writeln!(svg, "</svg>")
}

pub fn render_svg(info: &DayInfo, agenda: &DayAgenda, opts: RenderOptions) -> String {
    let mut svg = String::with_capacity(4096);
    if write_svg(&mut svg, info, agenda, opts).is_err() {
        return String::new();
    }
    svg
}

pub fn write_preview(path: &Path, content: &str) -> Result<(), String> {
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(|e| format!("failed to create preview dir: {e}"))?;
    }
    fs::write(path, content).map_err(|e| format!("failed to write preview: {e}"))
}
