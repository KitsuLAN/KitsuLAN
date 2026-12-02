// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// `ServerBlockchain` из td/e2e/TestBlockchain.{h,cpp} — модель сервера из тестов tde2e: полная
// проверка блоков и порядок рассылок проверки. Снимки, доказательства и журнал не перенесены.
//
// Сервер шифр не видит: он только проверяет и упорядочивает то, что присылают участники, и
// раздаёт блоки и рассылки в серверном формате (номер конструктора +1).
//
// KitsuLAN (Ш7д): проверка без записи и сведения о блоке (`BlockInfo`) — для правил ядра поверх
// проверок tde2e (кто кого может добавить и убрать); история в памяти — с пределом
// (`with_history`), рассылки прошлых высот — отдельно (`try_apply_broadcast_from`).

use std::collections::VecDeque;
use std::sync::Arc;

use crate::blockchain::{
    Block, Blockchain, GroupBroadcast, GroupState, ValidateOptions, flags, from_local_to_server,
};
use crate::call::CallVerificationChain;
use crate::error::{Error, Result};
use crate::keys::PublicKey;

/// Цепочка звонка на сервере.
#[derive(Clone, Debug)]
pub struct ServerBlockchain {
    blockchain: Blockchain,
    broadcast_chain: CallVerificationChain,
    /// Блоки в серверном формате; первый — высоты `first_height`.
    blocks: VecDeque<Vec<u8>>,
    first_height: i64,
    /// Рассылки в серверном формате; первая — номер `first_broadcast`.
    broadcast_blocks: VecDeque<Vec<u8>>,
    first_broadcast: i64,
    /// Сколько последних блоков держать; `None` — все (как в tde2e).
    keep_blocks: Option<usize>,
}

/// Высота цепочки блоков и число принятых рассылок минус один (`Height`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Height {
    pub height: i64,
    pub broadcast_height: i64,
}

/// Что делает блок: высота, ключ, которым он подписан, и состав после него.
#[derive(Clone, Debug)]
pub struct BlockInfo {
    pub height: i32,
    pub signer: PublicKey,
    pub group_state: Arc<GroupState>,
}

impl Default for ServerBlockchain {
    fn default() -> ServerBlockchain {
        ServerBlockchain {
            blockchain: Blockchain::create_empty(),
            broadcast_chain: CallVerificationChain::new(),
            blocks: VecDeque::new(),
            first_height: 0,
            broadcast_blocks: VecDeque::new(),
            first_broadcast: 0,
            keep_blocks: None,
        }
    }
}

impl ServerBlockchain {
    pub fn new() -> ServerBlockchain {
        ServerBlockchain::default()
    }

    /// Цепочка, которая держит только `keep_blocks` последних блоков (не меньше одного) и
    /// рассылки только последней высоты: новому участнику и отставшему нужен конец, а не вся
    /// история звонка.
    pub fn with_history(keep_blocks: usize) -> ServerBlockchain {
        ServerBlockchain {
            keep_blocks: Some(keep_blocks.max(1)),
            ..ServerBlockchain::default()
        }
    }

    /// Проверить блок участника (локальный формат) без записи: все проверки, как у
    /// `try_apply_block`.
    pub fn check_block(&self, block: &[u8]) -> Result<BlockInfo> {
        self.prepare(block).map(|prepared| prepared.info)
    }

    /// Блок от участника (локальный формат): все проверки, включая хеш хранилища.
    pub fn try_apply_block(&mut self, block: &[u8]) -> Result<BlockInfo> {
        let Prepared {
            server_block,
            blockchain,
            broadcast_chain,
            info,
        } = self.prepare(block)?;
        self.blockchain = blockchain;
        self.broadcast_chain = broadcast_chain;
        self.blocks.push_back(server_block);
        if let Some(keep) = self.keep_blocks {
            while self.blocks.len() > keep {
                self.blocks.pop_front();
                self.first_height += 1;
            }
            // Рассылки прошлых высот больше никому не нужны.
            self.first_broadcast += self.broadcast_blocks.len() as i64;
            self.broadcast_blocks.clear();
        }
        Ok(info)
    }

    fn prepare(&self, block: &[u8]) -> Result<Prepared> {
        let block = Block::from_tl_serialized(block)?;
        let options = ValidateOptions {
            permissions: flags::ALL_PERMISSIONS,
            validate_signature: true,
            validate_state_hash: true,
        };
        // Ключ подписи — как его ищет tde2e: из блока или первый участник прежнего состава.
        let signer = block
            .signature_public_key
            .or_else(|| {
                self.blockchain
                    .state()
                    .group_state()
                    .participants
                    .first()
                    .map(|p| p.public_key)
            })
            .ok_or_else(|| Error::plain("Unknown public key"))?;
        let height = block.height;
        let server_block = from_local_to_server(block.to_tl_serialized()?)?;
        let mut blockchain = self.blockchain.clone();
        blockchain.try_apply_block(block, options)?;
        let mut broadcast_chain = self.broadcast_chain.clone();
        broadcast_chain.on_new_main_block(&blockchain)?;
        let info = BlockInfo {
            height,
            signer,
            group_state: blockchain.state().group_state().clone(),
        };
        Ok(Prepared {
            server_block,
            blockchain,
            broadcast_chain,
            info,
        })
    }

    /// Рассылка от участника (локальный формат). Рассылки прошлых высот принимаются молча (и
    /// раздаются дальше), будущих — отвергаются.
    pub fn try_apply_broadcast(&mut self, broadcast: &[u8]) -> Result<()> {
        self.broadcast_chain.try_apply_block(broadcast)?;
        self.push_broadcast(broadcast)
    }

    /// Рассылка участника `user_id` (локальный формат): `Ok(true)` — принята для последней
    /// высоты, её раздают; `Ok(false)` — для прошлой, уже не нужна и не хранится. Рассылка от
    /// чужого имени отвергается до проверок.
    pub fn try_apply_broadcast_from(&mut self, user_id: i64, broadcast: &[u8]) -> Result<bool> {
        let parsed = GroupBroadcast::from_bytes(broadcast)?;
        if parsed.user_id() != user_id {
            return Err(Error::plain("Broadcast of another user"));
        }
        if i64::from(parsed.chain_height()) < self.blockchain.get_height() {
            return Ok(false);
        }
        self.broadcast_chain.try_apply_block(broadcast)?;
        self.push_broadcast(broadcast)?;
        Ok(true)
    }

    fn push_broadcast(&mut self, broadcast: &[u8]) -> Result<()> {
        self.broadcast_blocks
            .push_back(from_local_to_server(broadcast.to_vec())?);
        Ok(())
    }

    /// Блок `height` (`sub_chain == 0`) или рассылка номер `height` (`sub_chain == 1`) в
    /// серверном формате.
    pub fn get_block(&self, height: usize, sub_chain: i32) -> Result<Vec<u8>> {
        let invalid = || Error::plain(format!("Invalid height {height}"));
        let (items, first) = match sub_chain {
            0 => (&self.blocks, self.first_height),
            1 => (&self.broadcast_blocks, self.first_broadcast),
            _ => return Err(Error::plain("Invalid sub_chain")),
        };
        let index = (height as i64)
            .checked_sub(first)
            .and_then(|i| usize::try_from(i).ok())
            .ok_or_else(invalid)?;
        items.get(index).cloned().ok_or_else(invalid)
    }

    /// Блоки с высоты `from` (не раньше первого хранимого) в серверном формате: высота первого
    /// и сами блоки.
    pub fn blocks_from(&self, from: i64) -> (i64, Vec<Vec<u8>>) {
        tail(&self.blocks, self.first_height, from)
    }

    /// Рассылки с номера `from` (не раньше первой хранимой): номер первой и сами рассылки.
    pub fn broadcasts_from(&self, from: i64) -> (i64, Vec<Vec<u8>>) {
        tail(&self.broadcast_blocks, self.first_broadcast, from)
    }

    /// Номер следующей рассылки.
    pub fn next_broadcast(&self) -> i64 {
        self.first_broadcast + self.broadcast_blocks.len() as i64
    }

    pub fn get_height(&self) -> Height {
        Height {
            height: self.blockchain.get_height(),
            broadcast_height: self.next_broadcast() - 1,
        }
    }

    pub fn get_blockchain(&self) -> &Blockchain {
        &self.blockchain
    }

    pub fn broadcast_chain(&self) -> &CallVerificationChain {
        &self.broadcast_chain
    }
}

struct Prepared {
    server_block: Vec<u8>,
    blockchain: Blockchain,
    broadcast_chain: CallVerificationChain,
    info: BlockInfo,
}

fn tail(items: &VecDeque<Vec<u8>>, first: i64, from: i64) -> (i64, Vec<Vec<u8>>) {
    let start = from.max(first);
    let skip = usize::try_from(start - first).unwrap_or(usize::MAX);
    (start, items.iter().skip(skip).cloned().collect())
}
