use crate::dsp::{SoundBank, load_embedded_bank};
use crate::packs::load_custom_pack_bank;
use crate::profiles::{BUILT_IN, normalize_slug, resolve_switch};
use crate::settings::SettingsStore;

#[derive(Debug, Default)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "tracks five independent Friday Keys auto-sleep trigger signals"
)]
pub(crate) struct SleepTriggers {
    pub(crate) voice_active: bool,
    pub(crate) mic_active: bool,
    pub(crate) screen_share_active: bool,
    pub(crate) focus_active: bool,
    pub(crate) media_active: bool,
}

#[derive(Debug)]
pub(crate) struct KeysRuntime {
    pub(crate) store: SettingsStore,
    pub(crate) bank: SoundBank,
    pub(crate) active: bool,
    pub(crate) sleep: SleepTriggers,
}

impl KeysRuntime {
    pub(crate) fn new(store: SettingsStore) -> Self {
        let bank = build_bank(&store, &store.settings.active_switch);
        Self {
            store,
            bank,
            active: false,
            sleep: SleepTriggers::default(),
        }
    }

    pub(crate) fn sleep_reason(&self) -> Option<&'static str> {
        let s = &self.store.settings;
        if s.sleep_on_voice && self.sleep.voice_active {
            Some("Friday voice active")
        } else if s.sleep_on_mic && self.sleep.mic_active {
            Some("Microphone in use")
        } else if s.sleep_on_screen_share && self.sleep.screen_share_active {
            Some("Screen sharing active")
        } else if s.sleep_on_focus && self.sleep.focus_active {
            Some("Focus mode active")
        } else if s.sleep_on_media && self.sleep.media_active {
            Some("Media playing")
        } else {
            None
        }
    }

    pub(crate) fn resolve_switch_bank(&self, query: &str) -> Result<SoundBank, String> {
        if let Some(profile) = resolve_switch(query) {
            return load_embedded_bank(profile);
        }
        let norm = normalize_slug(query);
        let packs = self.store.list_custom_packs();
        if let Some(pack) = packs
            .iter()
            .find(|p| p.id == norm || normalize_slug(&p.name) == norm)
        {
            return load_custom_pack_bank(pack).map_err(|err| err.to_string());
        }
        Err(format!("Unknown switch or pack '{query}'."))
    }
}

pub(crate) fn build_bank(store: &SettingsStore, slug: &str) -> SoundBank {
    let norm = normalize_slug(slug);
    let packs = store.list_custom_packs();
    if let Some(pack) = packs.iter().find(|p| p.id == norm)
        && let Ok(loaded) = load_custom_pack_bank(pack)
    {
        return loaded;
    }
    let profile = resolve_switch(slug).unwrap_or(&BUILT_IN[0]);
    load_embedded_bank(profile).unwrap_or_else(|err| {
        eprintln!(
            "friday-keys: failed to decode embedded pack '{}': {err}",
            profile.slug
        );
        SoundBank {
            switch_id: profile.slug.to_owned(),
            custom: false,
            clips: Vec::new(),
            zone_down: std::array::from_fn(|_| 0..0),
            zone_up: std::array::from_fn(|_| 0..0),
            mouse_down_index: 0,
            mouse_up_index: 0,
            scroll_tick_index: 0,
        }
    })
}
