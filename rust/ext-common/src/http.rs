use std::sync::Once;
use std::time::Duration;

use reqwest::blocking::Client;

static CRYPTO_INIT: Once = Once::new();

pub fn init_crypto_provider() {
    CRYPTO_INIT.call_once(|| {
        if rustls::crypto::CryptoProvider::get_default().is_none() {
            #[expect(
                deprecated,
                reason = "ring avoids aws-lc-rs cmake/nasm toolchain requirements on Windows"
            )]
            let _installed = rustls::crypto::ring::default_provider().install_default();
        }
    });
}

pub fn build_client(timeout: Duration) -> Result<Client, String> {
    init_crypto_provider();
    Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(timeout)
        .pool_max_idle_per_host(4)
        .no_proxy()
        .build()
        .map_err(|err| format!("Could not initialize HTTP client: {err}"))
}

pub fn build_client_with_env_proxy(timeout: Duration) -> Result<Client, String> {
    init_crypto_provider();
    Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(timeout)
        .pool_max_idle_per_host(4)
        .build()
        .map_err(|err| format!("Could not initialize HTTP client: {err}"))
}
