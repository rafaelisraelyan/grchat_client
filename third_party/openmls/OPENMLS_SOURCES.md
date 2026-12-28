# Исходники компонентов OpenMLS для Windows x64

GRChat использует [Dart openmls 4.1.0](https://pub.dev/packages/openmls/versions/4.1.0) и [нативный мост openmls_frb 2.6.0](https://github.com/djx-y-z/openmls_dart/releases/tag/openmls_frb-2.6.0). В [архиве пакета](https://pub.dev/api/archives/openmls-4.1.0.tar.gz) находятся исходники моста, Cargo.toml и Cargo.lock. Ядро [OpenMLS 0.9.2](https://static.crates.io/crates/openmls/openmls-0.9.2.crate) имеет лицензию MIT.

В граф зависимостей этой сборки входят следующие компоненты [Mozilla Public License 2.0](https://www.mozilla.org/en-US/MPL/2.0/). По ссылкам доступны архивы исходного кода для указанных версий из Cargo.lock. Указан SHA-256 каждого архива.

| Компонент и исходники | SHA-256 |
| --- | --- |
| [hpke-rs 0.7.0](https://static.crates.io/crates/hpke-rs/hpke-rs-0.7.0.crate) | 812de62ab573b876c6c40d7553bae9402ae3bad95b64af06f964388eecb9b7b1 |
| [hpke-rs-crypto 0.7.0](https://static.crates.io/crates/hpke-rs-crypto/hpke-rs-crypto-0.7.0.crate) | d2c461da2e0c9c93d875b597f0c78214fb0d2d5c57834b2ef2a2fa057fa20e24 |
| [hpke-rs-libcrux 0.7.0](https://static.crates.io/crates/hpke-rs-libcrux/hpke-rs-libcrux-0.7.0.crate) | 4c1ace95ef11fbbd84527eada5fc1304f66720fc4c008db30d888d62d3c52613 |
| [hpke-rs-rust-crypto 0.7.0](https://static.crates.io/crates/hpke-rs-rust-crypto/hpke-rs-rust-crypto-0.7.0.crate) | 3a606ac19851da841862ef5f39d26d6227bfcfb4047417801a66c1f6e6652d71 |

Полные уведомления поставщика доступны в [OPENMLS_THIRD_PARTY_NOTICES.txt](OPENMLS_THIRD_PARTY_NOTICES.txt). Лицензия моста помещена в [OPENMLS_LICENSE.txt](OPENMLS_LICENSE.txt).
