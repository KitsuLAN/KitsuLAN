// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// `ServerBlockchain` из td/e2e/TestBlockchain.{h,cpp} — модель сервера из тестов tde2e: полная
// проверка блоков и порядок рассылок проверки. Снимки, доказательства и журнал не перенесены.
//
// Сервер шифр не видит: он только проверяет и упорядочивает то, что присылают участники, и
// раздаёт блоки и рассылки в серверном формате (номер конструктора +1).

use crate::blockchain::{Block, Blockchain, ValidateOptions, flags, from_local_to_server};
use crate::call::CallVerificationChain;
use crate::error::{Error, Result};

/// Цепочка звонка на сервере.
#[derive(Clone, Debug)]
pub struct ServerBlockchain {
    blockchain: Blockchain,
    broadcast_chain: CallVerificationChain,
    blocks: Vec<Block>,
    broadcast_blocks: Vec<Vec<u8>>,
}

/// Высота цепочки блоков и число принятых рассылок минус один (`Height`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Height {
    pub height: i64,
    pub broadcast_height: i64,
}

impl Default for ServerBlockchain {
    fn default() -> ServerBlockchain {
        ServerBlockchain {
            blockchain: Blockchain::create_empty(),
            broadcast_chain: CallVerificationChain::new(),
            blocks: Vec::new(),
            broadcast_blocks: Vec::new(),
        }
    }
}

impl ServerBlockchain {
    pub fn new() -> ServerBlockchain {
        ServerBlockchain::default()
    }

    /// Блок от участника (локальный формат): все проверки, включая хеш хранилища.
    pub fn try_apply_block(&mut self, block: &[u8]) -> Result<()> {
        let block = Block::from_tl_serialized(block)?;
        let options = ValidateOptions {
            permissions: flags::ALL_PERMISSIONS,
            validate_signature: true,
            validate_state_hash: true,
        };
        self.blockchain.try_apply_block(block.clone(), options)?;
        self.blocks.push(block);
        self.broadcast_chain.on_new_main_block(&self.blockchain)
    }

    /// Рассылка от участника (локальный формат). Рассылки прошлых высот принимаются молча (и
    /// раздаются дальше), будущих — отвергаются.
    pub fn try_apply_broadcast(&mut self, broadcast: &[u8]) -> Result<()> {
        self.broadcast_chain.try_apply_block(broadcast)?;
        self.broadcast_blocks.push(broadcast.to_vec());
        Ok(())
    }

    /// Блок `height` (`sub_chain == 0`) или рассылка номер `height` (`sub_chain == 1`) в
    /// серверном формате.
    pub fn get_block(&self, height: usize, sub_chain: i32) -> Result<Vec<u8>> {
        let invalid = || Error::plain(format!("Invalid height {height}"));
        match sub_chain {
            0 => {
                let block = self.blocks.get(height).ok_or_else(invalid)?;
                from_local_to_server(block.to_tl_serialized()?)
            }
            1 => {
                let broadcast = self.broadcast_blocks.get(height).ok_or_else(invalid)?;
                from_local_to_server(broadcast.clone())
            }
            _ => Err(Error::plain("Invalid sub_chain")),
        }
    }

    pub fn get_height(&self) -> Height {
        Height {
            height: self.blockchain.get_height(),
            broadcast_height: self.broadcast_blocks.len() as i64 - 1,
        }
    }

    pub fn get_blockchain(&self) -> &Blockchain {
        &self.blockchain
    }

    pub fn broadcast_chain(&self) -> &CallVerificationChain {
        &self.broadcast_chain
    }
}
