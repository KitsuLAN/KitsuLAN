// SPDX-License-Identifier: AGPL-3.0-or-later
// Сверка kitsulan-e2e с настоящим tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026,
// Boost Software License 1.0). Собирается против tde2e и tdutils, в cargo test не входит;
// как собрать — interop/README.md.
//
//   harness gen <файл>    — материал от C++: ключи, подписи, общие секреты, шифротексты, слова,
//                           блоки, пакеты звонка, рассылки проверки, эмодзи;
//   harness check <файл>  — проверка материала от Rust: tde2e принимает блоки и рассылки,
//                           расшифровывает пакеты и получает те же ключи, слова и эмодзи.
//
// Формат файла: строки «имя hex»; строки с # — комментарии.

#include "td/e2e/Blockchain.h"
#include "td/e2e/Call.h"
#include "td/e2e/Keys.h"
#include "td/e2e/MessageEncryption.h"
#include "td/e2e/Mnemonic.h"

#include "td/telegram/misc.h"

#include "td/utils/crypto.h"
#include "td/utils/logging.h"
#include "td/utils/misc.h"
#include "td/utils/Random.h"
#include "td/utils/SharedSlice.h"
#include "td/utils/Slice.h"

#include <cstdio>
#include <fstream>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

namespace tde2e_core {
// Доступ к детерминированному префиксу — так же, как в tde2e/test/encryption.cpp.
class EncryptionTest {
 public:
  static td::SecureString encrypt_deterministic(td::Slice data, td::Slice secret, td::Slice extra) {
    auto prefix = MessageEncryption::gen_deterministic_prefix(data.size(), 16);
    td::SecureString combined(prefix.size() + data.size());
    combined.as_mutable_slice().copy_from(prefix);
    combined.as_mutable_slice().substr(prefix.size()).copy_from(data);
    return MessageEncryption::encrypt_data_with_prefix(combined.as_slice(), secret, extra);
  }
};
}  // namespace tde2e_core

using namespace tde2e_core;

namespace {

constexpr int KEY_COUNT = 4;
constexpr td::int64 USER_BASE = 100;

int failures = 0;
int checks = 0;

void check(bool ok, const std::string &what) {
  checks++;
  if (!ok) {
    failures++;
    std::printf("FAIL %s\n", what.c_str());
  }
}

std::string sha256_str(td::Slice data) {
  std::string out(32, '\0');
  td::sha256(data, out);
  return out;
}

std::string hex(td::Slice data) {
  return td::hex_encode(data);
}

class Material {
 public:
  void put(const std::string &name, td::Slice value) {
    lines_.emplace_back(name, value.str());
  }
  void put_text(const std::string &name, const std::string &value) {
    put(name, value);
  }
  void put_int(const std::string &name, td::int64 value) {
    put(name, std::to_string(value));
  }

  bool has(const std::string &name) const {
    for (auto &line : lines_) {
      if (line.first == name) {
        return true;
      }
    }
    return false;
  }
  std::string get(const std::string &name) const {
    for (auto &line : lines_) {
      if (line.first == name) {
        return line.second;
      }
    }
    std::printf("FAIL missing %s\n", name.c_str());
    failures++;
    return {};
  }
  td::int64 get_int(const std::string &name) const {
    return std::stoll(get(name));
  }

  void save(const std::string &path) const {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    out << "# kitsulan-e2e interop: материал tde2e (C++). Строки «имя hex».\n";
    for (auto &line : lines_) {
      out << line.first << ' ' << hex(line.second) << '\n';
    }
  }

  static Material load(const std::string &path) {
    Material m;
    std::ifstream in(path, std::ios::binary);
    std::string line;
    while (std::getline(in, line)) {
      if (line.empty() || line[0] == '#') {
        continue;
      }
      auto pos = line.find(' ');
      auto name = line.substr(0, pos);
      auto value = pos == std::string::npos ? std::string() : line.substr(pos + 1);
      m.lines_.emplace_back(name, td::hex_decode(value).move_as_ok());
    }
    return m;
  }

 private:
  std::vector<std::pair<std::string, std::string>> lines_;
};

PrivateKey key_by_index(int i) {
  auto seed = sha256_str("kitsulan-e2e-interop/key/" + std::to_string(i));
  return PrivateKey::from_slice(seed).move_as_ok();
}

std::string to_server(td::Slice local) {
  return Blockchain::from_local_to_server(local.str()).move_as_ok();
}

std::string to_local(td::Slice server) {
  return Blockchain::from_server_to_local(server.str()).move_as_ok();
}

std::string join_words(const std::vector<std::string> &words) {
  std::string out;
  for (size_t i = 0; i < words.size(); i++) {
    if (i != 0) {
      out += ' ';
    }
    out += words[i];
  }
  return out;
}

std::string emoji_string(const std::string &emoji_hash) {
  if (emoji_hash.size() < 32) {
    return std::string();
  }
  return join_words(td::get_emoji_fingerprints(td::Slice(emoji_hash).ubegin()));
}

// Неверные «открытые ключи» для проверки перехода Эдвардс → Монтгомери без проверки точки.
std::vector<std::string> raw_public_keys() {
  std::vector<std::string> keys;
  for (int k = 0; k < 6; k++) {
    keys.push_back(sha256_str("kitsulan-e2e-interop/raw-point/" + std::to_string(k)));
  }
  keys.push_back(std::string(32, '\0'));  // y = 0
  std::string one(32, '\0');
  one[0] = 1;  // y = 1: обратного нет
  keys.push_back(one);
  std::string minus_one(32, '\xff');
  minus_one[0] = '\xec';
  minus_one[31] = '\x7f';  // y = -1: u = 0, нулевой X25519
  keys.push_back(minus_one);
  std::string high(32, '\x11');
  high[31] = '\xf1';  // старший бит выставлен
  keys.push_back(high);
  return keys;
}

struct MessageCase {
  std::string secret;
  std::string data;
  std::string extra;
};

std::vector<MessageCase> message_cases() {
  std::vector<MessageCase> cases;
  size_t sizes[] = {0, 1, 15, 16, 17, 31, 32, 100, 1000};
  int k = 0;
  for (auto size : sizes) {
    std::string data;
    for (size_t i = 0; i < size; i++) {
      data += static_cast<char>((i * 7 + k) & 0xff);
    }
    cases.push_back({sha256_str("secret/" + std::to_string(k)), data, k % 2 ? std::string("extra-data") : ""});
    k++;
  }
  return cases;
}

// Сценарий звонка: участники 100..103, ключи 0..3.
//   блок 0 — нулевой от 100; 1 — сам входит 101; 2 — сам входит 102;
//   3 — 101 меняет состав на {101, 102, 103}, 100 удалён.
// В сценарии с версией участников 1 ключи другие: tde2e запрещает два звонка с одним ключом.
struct Scenario {
  std::string prefix;
  int version;
  int key_offset;
};

const Scenario SCENARIOS[] = {{"call", 0, 0}, {"v1", 1, 4}};

GroupStateRef api_state(const Scenario &sc, const std::vector<int> &ids) {
  GroupState state;
  state.external_permissions = GroupParticipantFlags::AddUsers | GroupParticipantFlags::RemoveUsers;
  for (auto i : ids) {
    state.participants.push_back(
        GroupParticipant{USER_BASE + i, 3, key_by_index(sc.key_offset + i).to_public_key(), sc.version});
  }
  return std::make_shared<GroupState>(std::move(state));
}

std::unique_ptr<Call> make_call(const Scenario &sc, int i, td::Slice server_block) {
  auto r_call = Call::create(USER_BASE + i, key_by_index(sc.key_offset + i), server_block);
  if (r_call.is_error()) {
    std::printf("FAIL Call::create(%d): %s\n", i, r_call.error().message().c_str());
    failures++;
    return nullptr;
  }
  return std::make_unique<Call>(r_call.move_as_ok());
}

std::string export_key(const Call &call) {
  return call.shared_key().move_as_ok().as_slice().str();
}

// ---------------------------------------------------------------- gen

void gen_basic(Material &m) {
  for (int i = 0; i < KEY_COUNT; i++) {
    auto key = key_by_index(i);
    auto pfx = "key." + std::to_string(i);
    m.put(pfx + ".private", key.to_secure_string());
    m.put(pfx + ".public", key.to_public_key().to_u256().as_slice());
    auto message = "message " + std::to_string(i);
    m.put(pfx + ".message", message);
    m.put(pfx + ".signature", key.sign(message).move_as_ok().to_slice());
    for (int j = 0; j < KEY_COUNT; j++) {
      auto shared = key.compute_shared_secret(key_by_index(j).to_public_key()).move_as_ok();
      m.put("shared." + std::to_string(i) + "." + std::to_string(j), shared);
    }
  }

  auto raw = raw_public_keys();
  auto key0 = key_by_index(0);
  for (size_t k = 0; k < raw.size(); k++) {
    auto pfx = "raw." + std::to_string(k);
    m.put(pfx + ".public", raw[k]);
    auto r = key0.compute_shared_secret(PublicKey::from_slice(raw[k]).move_as_ok());
    m.put(pfx + ".shared", r.is_ok() ? r.ok().as_slice().str() : std::string("error"));
  }

  auto cases = message_cases();
  for (size_t k = 0; k < cases.size(); k++) {
    auto &c = cases[k];
    auto pfx = "msg." + std::to_string(k);
    m.put(pfx + ".secret", c.secret);
    m.put(pfx + ".data", c.data);
    m.put(pfx + ".extra", c.extra);
    td::UInt256 large_msg_id;
    auto encrypted = MessageEncryption::encrypt_data(c.data, c.secret, c.extra, &large_msg_id);
    m.put(pfx + ".encrypted", encrypted);
    m.put(pfx + ".large_msg_id", large_msg_id.as_slice());
    auto deterministic = EncryptionTest::encrypt_deterministic(c.data, c.secret, c.extra);
    m.put(pfx + ".deterministic", deterministic);
    auto header = sha256_str("header/" + std::to_string(k));
    m.put(pfx + ".header", header);
    m.put(pfx + ".encrypted_header",
          MessageEncryption::encrypt_header(header, encrypted, c.secret).move_as_ok());
  }

  for (int k = 0; k < 4; k++) {
    auto data = sha256_str("words/" + std::to_string(k));
    m.put("words." + std::to_string(k) + ".data", data);
    m.put_text("words." + std::to_string(k) + ".words", join_words(Mnemonic::generate_verification_words(data)));
    std::string emoji_hash(64, '\0');
    for (int i = 0; i < 64; i++) {
      emoji_hash[i] = static_cast<char>(data[i % 32] ^ i);
    }
    m.put("emoji." + std::to_string(k) + ".hash", emoji_hash);
    m.put_text("emoji." + std::to_string(k) + ".emoji", emoji_string(emoji_hash));
  }

  // Блоки со значениями и составом без общего ключа — подпись детерминирована, байты совпадают.
  auto chain = Blockchain::create_empty();
  for (int k = 0; k < 12; k++) {
    auto key = sha256_str("kv/" + std::to_string(k % 9));
    auto value = std::string(static_cast<size_t>(k * 13 % 300), static_cast<char>('a' + k));
    auto block = chain.set_value(key, value, key_by_index(k % 2));
    auto serialized = block.to_tl_serialized();
    m.put("kv.block." + std::to_string(k), serialized);
    chain.try_apply_block(block, {}).ensure();
    if (k == 3) {
      // Отдаём права набору участников: дальше блоки подписывают ключи 0 и 1.
      std::vector<Change> changes{
          Change{ChangeSetGroupState{std::make_shared<GroupState>(GroupState{
              {GroupParticipant{USER_BASE, GroupParticipantFlags::AllPermissions, key_by_index(0).to_public_key()},
               GroupParticipant{USER_BASE + 1, GroupParticipantFlags::SetValue, key_by_index(1).to_public_key()}},
              0})}}};
      auto group_block = chain.build_block(changes, key_by_index(0)).move_as_ok();
      m.put("kv.group_block", group_block.to_tl_serialized());
      chain.try_apply_block(group_block, {}).ensure();
    }
  }
  m.put("kv.final_hash", chain.state_.key_value_state_.get_hash().as_slice());
}

void gen_call(Material &m, const Scenario &sc) {
  const auto &pfx = sc.prefix;
  std::vector<std::string> blocks;
  std::map<int, std::unique_ptr<Call>> calls;

  auto record = [&](size_t height) {
    m.put(pfx + ".block." + std::to_string(height), blocks[height]);
    bool words_done = false;
    for (auto &it : calls) {
      if (it.second && it.second->get_status().is_ok()) {
        m.put(pfx + ".shared_key." + std::to_string(height) + "." + std::to_string(USER_BASE + it.first),
              export_key(*it.second));
        if (!words_done) {
          m.put_text(pfx + ".words." + std::to_string(height),
                     join_words(it.second->get_verification_words().move_as_ok().words));
          words_done = true;
        }
      }
    }
  };
  auto apply_all = [&](const std::string &block) {
    for (auto &it : calls) {
      if (it.second && it.second->get_status().is_ok()) {
        (void)it.second->apply_block(block);
      }
    }
  };

  blocks.push_back(
      to_server(Call::create_zero_block(key_by_index(sc.key_offset), api_state(sc, {0})).move_as_ok()));
  calls[0] = make_call(sc, 0, blocks[0]);
  record(0);

  for (int i = 1; i <= 2; i++) {
    auto self = GroupParticipant{USER_BASE + i, 3, key_by_index(sc.key_offset + i).to_public_key(), sc.version};
    auto block =
        to_server(Call::create_self_add_block(key_by_index(sc.key_offset + i), blocks.back(), self).move_as_ok());
    apply_all(block);
    blocks.push_back(block);
    calls[i] = make_call(sc, i, block);
    record(blocks.size() - 1);
  }

  auto block3 = to_server(calls[1]->build_change_state(api_state(sc, {1, 2, 3})).move_as_ok());
  apply_all(block3);
  blocks.push_back(block3);
  calls[3] = make_call(sc, 3, block3);
  record(3);
  check(calls[0]->get_status().is_error(), pfx + ": removed participant must fail");

  if (sc.version != 0) {
    return;
  }

  // Пакеты от 101 (у него ключи эпох 1, 2, 3) и от 103 (только 3).
  struct PacketCase {
    int sender;
    td::int32 channel;
    size_t prefix;
    size_t size;
  };
  PacketCase packet_cases[] = {{1, 0, 0, 0},  {1, 1, 0, 1},   {1, 1, 3, 15},   {1, 2, 1, 16},
                               {1, 0, 16, 100}, {1, 1023, 10, 1000}, {3, 5, 0, 33}, {3, 5, 4, 64}};
  int k = 0;
  for (auto &pc : packet_cases) {
    std::string plain;
    for (size_t i = 0; i < pc.size; i++) {
      plain += static_cast<char>((i * 31 + k) & 0xff);
    }
    auto packet = calls[pc.sender]->encrypt(pc.channel, plain, pc.prefix).move_as_ok();
    auto p = "pkt." + std::to_string(k);
    m.put_int(p + ".sender", USER_BASE + pc.sender);
    m.put_int(p + ".channel", pc.channel);
    m.put_int(p + ".prefix", static_cast<td::int64>(pc.prefix));
    m.put(p + ".plain", plain);
    m.put(p + ".packet", packet);
    // Сам tde2e тоже расшифровывает.
    int receiver = pc.sender == 1 ? 2 : 1;
    auto r = calls[receiver]->decrypt(USER_BASE + pc.sender, pc.channel, packet);
    check(r.is_ok() && r.ok() == plain, "self-check decrypt " + p);
    k++;
  }

  // Проверка на высоте 3: обязательства, затем раскрытия; рассылки — в порядке доставки.
  std::vector<std::string> messages;
  int ids[] = {1, 2, 3};
  for (int round = 0; round < 2; round++) {
    std::vector<std::string> outgoing;
    for (auto i : ids) {
      for (auto &msg : calls[i]->pull_outbound_messages().move_as_ok()) {
        outgoing.push_back(msg);
      }
    }
    for (auto &msg : outgoing) {
      messages.push_back(msg);
      for (auto i : ids) {
        calls[i]->receive_inbound_message(to_server(msg)).ensure();
      }
    }
  }
  for (size_t i = 0; i < messages.size(); i++) {
    m.put("vrf.msg." + std::to_string(i), messages[i]);
  }
  auto state = calls[1]->get_verification_state().move_as_ok();
  check(state.emoji_hash.has_value(), "emoji hash after reveal");
  for (auto i : ids) {
    check(calls[i]->get_verification_state().move_as_ok().emoji_hash == state.emoji_hash, "emoji hash equal");
  }
  m.put_int("vrf.height", state.height);
  m.put("vrf.emoji_hash", state.emoji_hash.value_or(""));
  m.put_text("vrf.emoji", emoji_string(state.emoji_hash.value_or(std::string(64, '\0'))));
}

// ---------------------------------------------------------------- check

void check_basic(const Material &m) {
  for (int i = 0; i < KEY_COUNT; i++) {
    auto key = key_by_index(i);
    auto pfx = "key." + std::to_string(i);
    check(m.get(pfx + ".public") == key.to_public_key().to_u256().as_slice().str(), pfx + ".public");
    auto message = m.get(pfx + ".message");
    auto signature = m.get(pfx + ".signature");
    check(signature == key.sign(message).move_as_ok().to_slice().str(), pfx + ".signature equal");
    check(key.to_public_key().verify(message, Signature::from_slice(signature).move_as_ok()).is_ok(),
          pfx + ".signature verify");
    for (int j = 0; j < KEY_COUNT; j++) {
      auto name = "shared." + std::to_string(i) + "." + std::to_string(j);
      auto shared = key.compute_shared_secret(key_by_index(j).to_public_key()).move_as_ok();
      check(m.get(name) == shared.as_slice().str(), name);
    }
  }

  auto raw = raw_public_keys();
  auto key0 = key_by_index(0);
  for (size_t k = 0; k < raw.size(); k++) {
    auto pfx = "raw." + std::to_string(k);
    auto r = key0.compute_shared_secret(PublicKey::from_slice(raw[k]).move_as_ok());
    check(m.get(pfx + ".shared") == (r.is_ok() ? r.ok().as_slice().str() : std::string("error")), pfx);
  }

  auto cases = message_cases();
  for (size_t k = 0; k < cases.size(); k++) {
    auto pfx = "msg." + std::to_string(k);
    auto secret = m.get(pfx + ".secret");
    auto data = m.get(pfx + ".data");
    auto extra = m.get(pfx + ".extra");
    auto encrypted = m.get(pfx + ".encrypted");
    td::UInt256 large_msg_id;
    auto r = MessageEncryption::decrypt_data(encrypted, secret, extra, &large_msg_id);
    check(r.is_ok() && r.ok().as_slice() == data, pfx + " decrypt");
    check(m.get(pfx + ".large_msg_id") == large_msg_id.as_slice().str(), pfx + " large_msg_id");
    check(m.get(pfx + ".deterministic") ==
              EncryptionTest::encrypt_deterministic(data, secret, extra).as_slice().str(),
          pfx + " deterministic");
    auto header = m.get(pfx + ".header");
    auto encrypted_header = m.get(pfx + ".encrypted_header");
    check(encrypted_header ==
              MessageEncryption::encrypt_header(header, encrypted, secret).move_as_ok().as_slice().str(),
          pfx + " encrypt_header");
    auto decrypted_header = MessageEncryption::decrypt_header(encrypted_header, encrypted, secret);
    check(decrypted_header.is_ok() && decrypted_header.ok().as_slice() == header, pfx + " decrypt_header");
  }

  for (int k = 0; k < 4; k++) {
    auto data = m.get("words." + std::to_string(k) + ".data");
    check(m.get("words." + std::to_string(k) + ".words") ==
              join_words(Mnemonic::generate_verification_words(data)),
          "words." + std::to_string(k));
    auto emoji_hash = m.get("emoji." + std::to_string(k) + ".hash");
    check(m.get("emoji." + std::to_string(k) + ".emoji") == emoji_string(emoji_hash), "emoji." + std::to_string(k));
  }

  // Блоки со значениями: полная проверка (хеш хранилища) и совпадение байт с нашими.
  auto chain = Blockchain::create_empty();
  for (int k = 0; k < 12; k++) {
    auto name = "kv.block." + std::to_string(k);
    auto bytes = m.get(name);
    auto r_block = Block::from_tl_serialized(bytes);
    check(r_block.is_ok(), name + " parse");
    if (r_block.is_error()) {
      return;
    }
    auto key = sha256_str("kv/" + std::to_string(k % 9));
    auto value = std::string(static_cast<size_t>(k * 13 % 300), static_cast<char>('a' + k));
    auto own = chain.set_value(key, value, key_by_index(k % 2));
    check(own.to_tl_serialized() == bytes, name + " bytes equal");
    auto status = chain.try_apply_block(r_block.move_as_ok(), {});
    check(status.is_ok(), name + " apply: " + status.message().str());
    if (k == 3) {
      auto group_bytes = m.get("kv.group_block");
      auto group_block = Block::from_tl_serialized(group_bytes).move_as_ok();
      check(group_block.to_tl_serialized() == group_bytes, "kv.group_block roundtrip");
      auto group_status = chain.try_apply_block(group_block, {});
      check(group_status.is_ok(), "kv.group_block apply: " + group_status.message().str());
    }
  }
  check(m.get("kv.final_hash") == chain.state_.key_value_state_.get_hash().as_slice().str(), "kv.final_hash");
}

void check_call(const Material &m, const Scenario &sc) {
  const auto &pfx = sc.prefix;
  std::vector<std::string> blocks;
  for (int h = 0; m.has(pfx + ".block." + std::to_string(h)); h++) {
    blocks.push_back(m.get(pfx + ".block." + std::to_string(h)));
  }
  check(blocks.size() == 4, pfx + ": 4 blocks");
  if (blocks.size() != 4) {
    return;
  }

  // Сервер: полная проверка каждого блока.
  auto chain = Blockchain::create_empty();
  for (size_t h = 0; h < blocks.size(); h++) {
    auto r_block = Block::from_tl_serialized(to_local(blocks[h]));
    check(r_block.is_ok(), pfx + ".block parse " + std::to_string(h));
    if (r_block.is_error()) {
      return;
    }
    auto status = chain.try_apply_block(r_block.move_as_ok(), {});
    check(status.is_ok(), pfx + ".block server apply " + std::to_string(h) + ": " + status.message().str());
  }

  // Участники: вход с «своего» блока, затем остальные блоки.
  std::map<int, std::unique_ptr<Call>> calls;
  auto compare = [&](size_t h) {
    for (auto &it : calls) {
      if (!it.second || it.second->get_status().is_error()) {
        continue;
      }
      auto name = pfx + ".shared_key." + std::to_string(h) + "." + std::to_string(USER_BASE + it.first);
      check(m.has(name) && m.get(name) == export_key(*it.second), name);
      auto words_name = pfx + ".words." + std::to_string(h);
      check(m.get(words_name) == join_words(it.second->get_verification_words().move_as_ok().words),
            words_name + " user " + std::to_string(it.first));
    }
  };
  for (size_t h = 0; h < blocks.size(); h++) {
    for (auto &it : calls) {
      if (it.second && it.second->get_status().is_ok()) {
        auto status = it.second->apply_block(blocks[h]);
        bool removed = h == 3 && it.first == 0;
        check(status.is_ok() != removed, pfx + " apply block " + std::to_string(h) + " user " + std::to_string(it.first));
      }
    }
    calls[static_cast<int>(h)] = make_call(sc, static_cast<int>(h), blocks[h]);
    compare(h);
  }

  if (sc.version != 0) {
    return;
  }

  for (int k = 0; m.has("pkt." + std::to_string(k) + ".packet"); k++) {
    auto p = "pkt." + std::to_string(k);
    auto sender = m.get_int(p + ".sender");
    auto channel = static_cast<td::int32>(m.get_int(p + ".channel"));
    auto packet = m.get(p + ".packet");
    auto plain = m.get(p + ".plain");
    auto prefix = static_cast<size_t>(m.get_int(p + ".prefix"));
    check(packet.substr(0, prefix) == plain.substr(0, prefix), p + " clear prefix");
    for (int receiver = 1; receiver <= 3; receiver++) {
      if (USER_BASE + receiver == sender) {
        continue;
      }
      if (!calls[receiver] || calls[receiver]->get_status().is_error()) {
        check(false, p + " receiver " + std::to_string(receiver) + " has failed call");
        continue;
      }
      auto r = calls[receiver]->decrypt(sender, channel, packet);
      check(r.is_ok() && r.ok() == plain,
            p + " decrypt by " + std::to_string(receiver) + (r.is_error() ? ": " + r.error().message().str() : ""));
    }
  }

  // Рассылки проверки: серверная цепочка и участники.
  CallVerificationChain server_chain;
  server_chain.on_new_main_block(chain);
  std::vector<std::string> messages;
  for (int k = 0; m.has("vrf.msg." + std::to_string(k)); k++) {
    messages.push_back(m.get("vrf.msg." + std::to_string(k)));
  }
  check(messages.size() == 6, "vrf: 6 messages");
  // Свои обязательства участники не отправляют, но забрать их нужно: иначе tde2e упадёт на
  // CHECK, когда соберёт обязательства всех и начнёт раскрытие.
  for (int i = 1; i <= 3; i++) {
    if (!calls[i]) {
      return;
    }
    (void)calls[i]->pull_outbound_messages();
  }
  for (size_t k = 0; k < messages.size(); k++) {
    auto status = server_chain.try_apply_block(messages[k]);
    check(status.is_ok(), "vrf.msg." + std::to_string(k) + " server: " + status.message().str());
    for (int i = 1; i <= 3; i++) {
      auto r = calls[i]->receive_inbound_message(to_server(messages[k]));
      check(r.is_ok(), "vrf.msg." + std::to_string(k) + " participant " + std::to_string(i));
    }
  }
  auto expected = m.get("vrf.emoji_hash");
  auto state = server_chain.get_verification_state();
  check(state.emoji_hash.has_value() && state.emoji_hash.value() == expected, "vrf.emoji_hash server");
  check(state.height == m.get_int("vrf.height"), "vrf.height");
  for (int i = 1; i <= 3; i++) {
    auto r_state = calls[i]->get_verification_state();
    check(r_state.is_ok() && r_state.ok().emoji_hash.has_value() && r_state.ok().emoji_hash.value() == expected,
          "vrf.emoji_hash participant " + std::to_string(i));
  }
  check(m.get("vrf.emoji") == emoji_string(expected), "vrf.emoji");
}

}  // namespace

int main(int argc, char **argv) {
  if (argc != 3) {
    std::fprintf(stderr, "usage: %s gen|check <file>\n", argv[0]);
    return 2;
  }
  SET_VERBOSITY_LEVEL(VERBOSITY_NAME(FATAL));
  std::string mode = argv[1];
  std::string path = argv[2];
  if (mode == "gen") {
    Material m;
    gen_basic(m);
    for (auto &sc : SCENARIOS) {
      gen_call(m, sc);
    }
    m.save(path);
    std::printf("gen: %d self-checks, %d failures\n", checks, failures);
  } else if (mode == "check") {
    auto m = Material::load(path);
    check_basic(m);
    for (auto &sc : SCENARIOS) {
      check_call(m, sc);
    }
    std::printf("check: %d checks, %d failures\n", checks, failures);
  } else {
    std::fprintf(stderr, "unknown mode %s\n", mode.c_str());
    return 2;
  }
  return failures == 0 ? 0 : 1;
}
