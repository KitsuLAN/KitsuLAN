// SPDX-License-Identifier: AGPL-3.0-or-later
//! Типы контракта (`proto/kitsulan/*/v1`), сгенерированные в `build.rs`.

#![allow(clippy::all, missing_docs)]

macro_rules! package {
    ($file:literal) => {
        include!(concat!(env!("OUT_DIR"), "/", $file));
    };
}

pub mod kitsulan {
    pub mod common {
        pub mod v1 {
            package!("kitsulan.common.v1.rs");
        }
    }
    pub mod direct {
        pub mod v1 {
            package!("kitsulan.direct.v1.rs");
        }
    }
    pub mod gateway {
        pub mod v1 {
            package!("kitsulan.gateway.v1.rs");
        }
    }
    pub mod guild {
        pub mod v1 {
            package!("kitsulan.guild.v1.rs");
        }
    }
    pub mod home {
        pub mod v1 {
            package!("kitsulan.home.v1.rs");
        }
    }
    pub mod page {
        pub mod v1 {
            package!("kitsulan.page.v1.rs");
        }
    }
    pub mod identity {
        pub mod v1 {
            package!("kitsulan.identity.v1.rs");
        }
    }
    pub mod message {
        pub mod v1 {
            package!("kitsulan.message.v1.rs");
        }
    }
    pub mod relationship {
        pub mod v1 {
            package!("kitsulan.relationship.v1.rs");
        }
    }
    pub mod settings {
        pub mod v1 {
            package!("kitsulan.settings.v1.rs");
        }
    }
    pub mod thread {
        pub mod v1 {
            package!("kitsulan.thread.v1.rs");
        }
    }
}

pub use kitsulan::common::v1 as common;
pub use kitsulan::gateway::v1 as gateway;
pub use kitsulan::message::v1 as message;
