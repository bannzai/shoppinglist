const fs = require('fs');
const path = require('path');
const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require('@firebase/rules-unit-testing');
const {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  onSnapshot,
  orderBy,
  query,
  setDoc,
  Timestamp,
  updateDoc,
  where,
  arrayRemove,
  arrayUnion,
} = require('firebase/firestore');

// demo- 接頭辞により Emulator が demo モード (実プロジェクト不要) で動作する。
// package.json の `firebase emulators:exec --project demo-shoppinglist` と一致させる。
const PROJECT_ID = 'demo-shoppinglist';
const RULES_PATH = path.resolve(__dirname, '..', 'firestore.rules');

// emulators:exec が子プロセスに設定する FIRESTORE_EMULATOR_HOST ("host:port") から接続先を得る。
const [EMULATOR_HOST, EMULATOR_PORT] = (
  process.env.FIRESTORE_EMULATOR_HOST ?? '127.0.0.1:8080'
).split(':');

let testEnv;

beforeAll(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: {
      rules: fs.readFileSync(RULES_PATH, 'utf8'),
      host: EMULATOR_HOST,
      port: Number(EMULATOR_PORT),
    },
  });
});

afterAll(async () => {
  await testEnv.cleanup();
});

// 認証コンテキストの Firestore を返す。request.auth.uid が引数の uid になる。
function db(uid) {
  return testEnv.authenticatedContext(uid).firestore();
}

// 未認証コンテキストの Firestore を返す。request.auth == null になる。
function unauthDb() {
  return testEnv.unauthenticatedContext().firestore();
}

// rules を無効化してテスト用データを seed する。
// (既存 axis / receipt 等に対する read/update/delete を検証するため)
async function seed(pathStr, data) {
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), pathStr), data);
  });
}

async function removeSeed(pathStr) {
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    await deleteDoc(doc(ctx.firestore(), pathStr));
  });
}

// 各テストごとにデータをクリアし、rules を無効化した状態で groups/{id} 本体を seed する。
// (isMember / isGroupMember は groups/{id} の memberUserIDs を参照するため本体が必須)
beforeEach(async () => {
  await testEnv.clearFirestore();
  await seed('groups/g1', {
    id: 'g1',
    ownerUserID: 'alice',
    memberUserIDs: ['alice', 'bob'],
    name: 'テストグループ',
  });
});

// 1. users ツリー（本人のみ）
describe('users ツリー（本人のみ read/write 可）', () => {
  test('本人 alice は users/alice を read/write できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'users/alice'), { id: 'alice' }));
    await assertSucceeds(getDoc(doc(d, 'users/alice')));
  });

  test('本人 alice は users/alice/privates/x を read/write できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'users/alice/privates/x'), { value: 1 }));
    await assertSucceeds(getDoc(doc(d, 'users/alice/privates/x')));
  });

  test('本人 alice は users/alice/aiUsage/2026-07 を read できるが write できない', async () => {
    await seed('users/alice/aiUsage/2026-07', { imageRecognitionCount: 5 });
    const d = db('alice');
    await assertSucceeds(getDoc(doc(d, 'users/alice/aiUsage/2026-07')));
    await assertFails(setDoc(doc(d, 'users/alice/aiUsage/2026-07'), { imageRecognitionCount: -1000 }));
    await assertFails(updateDoc(doc(d, 'users/alice/aiUsage/2026-07'), { imageRecognitionCount: 0 }));
    await assertFails(deleteDoc(doc(d, 'users/alice/aiUsage/2026-07')));
    await assertFails(setDoc(doc(d, 'users/alice/aiUsage/2026-08'), { imageRecognitionCount: 0 }));
  });

  test('他人 bob は users/alice ツリーを read/write できない', async () => {
    const d = db('bob');
    await assertFails(getDoc(doc(d, 'users/alice')));
    await assertFails(setDoc(doc(d, 'users/alice'), { id: 'alice' }));
    await assertFails(getDoc(doc(d, 'users/alice/privates/x')));
    await assertFails(setDoc(doc(d, 'users/alice/privates/x'), { value: 1 }));
    await assertFails(getDoc(doc(d, 'users/alice/aiUsage/2026-07')));
    await assertFails(setDoc(doc(d, 'users/alice/aiUsage/2026-07'), { count: 1 }));
  });

  test('未認証は users/alice ツリーを read/write できない', async () => {
    const d = unauthDb();
    await assertFails(getDoc(doc(d, 'users/alice')));
    await assertFails(setDoc(doc(d, 'users/alice'), { id: 'alice' }));
    await assertFails(getDoc(doc(d, 'users/alice/privates/x')));
    await assertFails(setDoc(doc(d, 'users/alice/aiUsage/2026-07'), { count: 1 }));
  });
});

// 2. デバッグユーザーパターン（{uid}_debug_{n}）
describe('デバッグユーザーパターン（{uid}_debug_{n}）', () => {
  test('alice は users/alice_debug_1（+ privates）を read/write できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'users/alice_debug_1'), { id: 'alice_debug_1' }));
    await assertSucceeds(getDoc(doc(d, 'users/alice_debug_1')));
    await assertSucceeds(setDoc(doc(d, 'users/alice_debug_1/privates/x'), { value: 1 }));
  });

  test('alice は users/alice_debug_1/aiUsage を read できるが write できない', async () => {
    await seed('users/alice_debug_1/aiUsage/2026-07', { imageRecognitionCount: 5 });
    const d = db('alice');
    await assertSucceeds(getDoc(doc(d, 'users/alice_debug_1/aiUsage/2026-07')));
    await assertFails(setDoc(doc(d, 'users/alice_debug_1/aiUsage/2026-07'), { imageRecognitionCount: -1000 }));
    await assertFails(updateDoc(doc(d, 'users/alice_debug_1/aiUsage/2026-07'), { imageRecognitionCount: 0 }));
    await assertFails(deleteDoc(doc(d, 'users/alice_debug_1/aiUsage/2026-07')));
  });

  test('alice は他人のデバッグユーザー users/bob_debug_1 を操作できない', async () => {
    const d = db('alice');
    await assertFails(getDoc(doc(d, 'users/bob_debug_1')));
    await assertFails(setDoc(doc(d, 'users/bob_debug_1'), { id: 'bob_debug_1' }));
  });

  test('数字でない users/alice_debug_x は拒否される', async () => {
    const d = db('alice');
    await assertFails(getDoc(doc(d, 'users/alice_debug_x')));
    await assertFails(setDoc(doc(d, 'users/alice_debug_x'), { id: 'alice_debug_x' }));
  });
});

// 3. groupInvitations（Functions Admin SDK 経由のみ）
describe('groupInvitations（クライアント直アクセス全拒否）', () => {
  test('認証済みでも read/write とも拒否', async () => {
    const d = db('alice');
    await assertFails(getDoc(doc(d, 'groupInvitations/inv1')));
    await assertFails(setDoc(doc(d, 'groupInvitations/inv1'), { value: 1 }));
  });
});

// 4. inquiries（submitInquiry Function の Admin SDK 経由のみ）
describe('inquiries（クライアント直アクセス全拒否）', () => {
  test('認証済みでも read/write とも拒否', async () => {
    const d = db('alice');
    await assertFails(getDoc(doc(d, 'inquiries/i1')));
    await assertFails(setDoc(doc(d, 'inquiries/i1'), { value: 1 }));
  });
});

// 5. groups 本体
describe('groups 本体', () => {
  test('メンバー bob は read と name の update ができる', async () => {
    const d = db('bob');
    await assertSucceeds(getDoc(doc(d, 'groups/g1')));
    await assertSucceeds(updateDoc(doc(d, 'groups/g1'), { name: '更新' }));
  });

  test('同じ ownerUserID / memberUserIDs を含む Group 全体の set merge は通る', async () => {
    const d = db('bob');
    await assertSucceeds(
      setDoc(
        doc(d, 'groups/g1'),
        { id: 'g1', ownerUserID: 'alice', memberUserIDs: ['alice', 'bob'], name: '更新' },
        { merge: true }
      )
    );
  });

  test('ownerUserID を持たないレガシーグループに ownerUserID: null を含めて set merge できる', async () => {
    await seed('groups/g1', { id: 'g1', memberUserIDs: ['alice', 'bob'], name: 'テストグループ' });
    const d = db('bob');
    await assertSucceeds(
      setDoc(
        doc(d, 'groups/g1'),
        { id: 'g1', ownerUserID: null, memberUserIDs: ['alice', 'bob'], name: '更新' },
        { merge: true }
      )
    );
  });

  test('非オーナー bob は ownerUserID を自分・null に変更できない', async () => {
    const d = db('bob');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { ownerUserID: 'bob' }));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { ownerUserID: null }));
  });

  test('レガシーグループで非オーナー bob が ownerUserID を自分に設定できない', async () => {
    await seed('groups/g1', { id: 'g1', memberUserIDs: ['alice', 'bob'], name: 'テストグループ' });
    const d = db('bob');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { ownerUserID: 'bob' }));
  });

  test('非オーナー bob は他のメンバーの除去・部外者の追加をできない', async () => {
    const d = db('bob');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayRemove('alice') }));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayUnion('charlie') }));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: ['bob'] }));
  });

  test('オーナー alice も memberUserIDs に部外者を追加できない', async () => {
    const d = db('alice');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayUnion('charlie') }));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayRemove('bob') }));
  });

  test('自分の脱退（自分の uid だけを arrayRemove）は通る', async () => {
    const d = db('bob');
    await assertSucceeds(updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayRemove('bob') }));
  });

  test('自分の脱退と同時に ownerUserID を変えることはできない', async () => {
    const d = db('bob');
    await assertFails(
      updateDoc(doc(d, 'groups/g1'), { memberUserIDs: arrayRemove('bob'), ownerUserID: 'bob' })
    );
  });

  test('非オーナー bob は delete できない', async () => {
    const d = db('bob');
    await assertFails(deleteDoc(doc(d, 'groups/g1')));
  });

  test('オーナー alice は delete できる', async () => {
    const d = db('alice');
    await assertSucceeds(deleteDoc(doc(d, 'groups/g1')));
  });

  test('クライアントからの create は拒否（createGroup Function 経由のみ）', async () => {
    const d = db('alice');
    await assertFails(
      setDoc(doc(d, 'groups/g2'), { id: 'g2', memberUserIDs: ['alice'], name: '新規' })
    );
  });

  test('非メンバー charlie は read/update/delete 拒否', async () => {
    const d = db('charlie');
    await assertFails(getDoc(doc(d, 'groups/g1')));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { name: '更新' }));
    await assertFails(deleteDoc(doc(d, 'groups/g1')));
  });

  test('未認証は read/update 拒否', async () => {
    const d = unauthDb();
    await assertFails(getDoc(doc(d, 'groups/g1')));
    await assertFails(updateDoc(doc(d, 'groups/g1'), { name: '更新' }));
  });

  test('メンバーでも activeShoppingListCount は書き換えられない（updateActiveShoppingListCount Function だけが保つ）', async () => {
    await seed('groups/g1', {
      id: 'g1',
      memberUserIDs: ['alice', 'bob'],
      name: 'テストグループ',
      activeShoppingListCount: 20,
    });
    const d = db('alice');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { activeShoppingListCount: 0 }));
    await assertSucceeds(
      setDoc(doc(d, 'groups/g1'), { name: '更新' }, { merge: true })
    );
  });

  test('activeShoppingListCount が無いグループに足すことも拒否', async () => {
    const d = db('alice');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { activeShoppingListCount: 0 }));
  });

  test('メンバーでも ownerUserID は書き換えられない（オーナーのプレミアム状態で上限を外すため）', async () => {
    await seed('groups/g1', {
      id: 'g1',
      ownerUserID: 'bob',
      memberUserIDs: ['alice', 'bob'],
      name: 'テストグループ',
    });
    const d = db('alice');
    await assertFails(updateDoc(doc(d, 'groups/g1'), { ownerUserID: 'alice' }));
    // GroupNameUpdate と同じく、同じ ownerUserID を含めた merge set は通る
    await assertSucceeds(
      setDoc(doc(d, 'groups/g1'), { ownerUserID: 'bob', name: '更新' }, { merge: true })
    );
  });
});

// 6. groups/{id}/userProfiles・shoppingLocations（メンバーのみ）
describe('groups/{id}/userProfiles・shoppingLocations（メンバーのみ）', () => {
  test('メンバー alice は read/write できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'groups/g1/userProfiles/p1'), { name: 'A' }));
    await assertSucceeds(getDoc(doc(d, 'groups/g1/userProfiles/p1')));
    await assertSucceeds(setDoc(doc(d, 'groups/g1/shoppingLocations/loc1'), { name: 'スーパー' }));
    await assertSucceeds(getDoc(doc(d, 'groups/g1/shoppingLocations/loc1')));
  });

  test('非メンバー charlie は read/write 拒否', async () => {
    const d = db('charlie');
    await assertFails(getDoc(doc(d, 'groups/g1/userProfiles/p1')));
    await assertFails(setDoc(doc(d, 'groups/g1/userProfiles/p1'), { name: 'A' }));
    await assertFails(getDoc(doc(d, 'groups/g1/shoppingLocations/loc1')));
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLocations/loc1'), { name: 'x' }));
  });

  test('未認証は read/write 拒否', async () => {
    const d = unauthDb();
    await assertFails(getDoc(doc(d, 'groups/g1/userProfiles/p1')));
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLocations/loc1'), { name: 'x' }));
  });
});

// 7. groups/{id}/shoppingLists と shoppingLists/{id}/items（メンバーのみ）
describe('groups/{id}/shoppingLists と items（メンバーのみ）', () => {
  test('メンバー alice は shoppingList と item を read/write できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'groups/g1/shoppingLists/sl1'), { name: 'リスト' }));
    await assertSucceeds(getDoc(doc(d, 'groups/g1/shoppingLists/sl1')));
    await assertSucceeds(setDoc(doc(d, 'groups/g1/shoppingLists/sl1/items/it1'), { name: '牛乳' }));
    await assertSucceeds(getDoc(doc(d, 'groups/g1/shoppingLists/sl1/items/it1')));
  });

  test('非メンバー charlie は read/write 拒否', async () => {
    const d = db('charlie');
    await assertFails(getDoc(doc(d, 'groups/g1/shoppingLists/sl1')));
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLists/sl1'), { name: 'x' }));
    await assertFails(getDoc(doc(d, 'groups/g1/shoppingLists/sl1/items/it1')));
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLists/sl1/items/it1'), { name: 'x' }));
  });
});

// 7-2. 無料プランの active な買い物リスト数の上限（Issue #683）
describe('groups/{id}/shoppingLists の無料プラン上限', () => {
  const FREE_LIMIT = 20;
  const ONE_DAY_MILLISECONDS = 24 * 60 * 60 * 1000;

  // オーナー bob、メンバー alice のグループを、active なリスト数 activeShoppingListCount で seed する。
  async function seedGroup(activeShoppingListCount) {
    await seed('groups/g1', {
      id: 'g1',
      ownerUserID: 'bob',
      memberUserIDs: ['alice', 'bob'],
      name: 'テストグループ',
      activeShoppingListCount,
    });
  }

  // syncPremiumEntitlement Function が書く形でプレミアム状態の写しを seed する。
  // serverUpdatedDateTime は同期した日時で、既定は今 (rules の 1 日の再検証期限内)。
  async function seedPremiumEntitlement(
    userID,
    { isPremium, expiresDateTime, serverUpdatedDateTime = Timestamp.now() }
  ) {
    await seed(`users/${userID}/premiumEntitlements/PremiumEntitlement_users_${userID}`, {
      userID,
      isPremium,
      expiresDateTime,
      serverUpdatedDateTime,
    });
  }

  test('同期から 1 日を過ぎた写しは無料として扱う（返金後に同期を止めたクライアント対策）', async () => {
    await seedGroup(FREE_LIMIT);
    await seedPremiumEntitlement('alice', {
      isPremium: true,
      expiresDateTime: null,
      serverUpdatedDateTime: Timestamp.fromMillis(Date.now() - 2 * ONE_DAY_MILLISECONDS),
    });
    await assertFails(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('上限未満なら無料ユーザーも active なリストを作成できる', async () => {
    await seedGroup(FREE_LIMIT - 1);
    await assertSucceeds(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('activeShoppingListCount が未設定のグループは 0 件として扱う', async () => {
    await assertSucceeds(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('上限に達したグループでは無料ユーザーの active なリスト作成を拒否', async () => {
    await seedGroup(FREE_LIMIT);
    const d = db('alice');
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLists/new'), { status: 'active' }));
    // status 欠落はクライアントの既定値 active として扱うため拒否
    await assertFails(setDoc(doc(d, 'groups/g1/shoppingLists/new'), { name: 'x' }));
  });

  test('上限に達していても作成者がプレミアムなら作成できる', async () => {
    await seedGroup(FREE_LIMIT);
    await seedPremiumEntitlement('alice', {
      isPremium: true,
      expiresDateTime: Timestamp.fromMillis(Date.now() + ONE_DAY_MILLISECONDS),
    });
    await assertSucceeds(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('上限に達していてもオーナーがプレミアム（無期限）ならメンバーも作成できる', async () => {
    await seedGroup(FREE_LIMIT);
    await seedPremiumEntitlement('bob', { isPremium: true, expiresDateTime: null });
    await assertSucceeds(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('有効期限切れ・isPremium: false の写しは無料として扱う', async () => {
    await seedGroup(FREE_LIMIT);
    await seedPremiumEntitlement('alice', {
      isPremium: true,
      expiresDateTime: Timestamp.fromMillis(Date.now() - ONE_DAY_MILLISECONDS),
    });
    await seedPremiumEntitlement('bob', { isPremium: false, expiresDateTime: null });
    await assertFails(
      setDoc(doc(db('alice'), 'groups/g1/shoppingLists/new'), { status: 'active' })
    );
  });

  test('上限に達していても done / archived での作成と、active なリストの更新・削除はできる', async () => {
    await seedGroup(FREE_LIMIT);
    await seed('groups/g1/shoppingLists/existing', { status: 'active', name: '既存' });
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, 'groups/g1/shoppingLists/done'), { status: 'done' }));
    await assertSucceeds(
      updateDoc(doc(d, 'groups/g1/shoppingLists/existing'), { name: '名前変更' })
    );
    await assertSucceeds(
      updateDoc(doc(d, 'groups/g1/shoppingLists/existing'), { status: 'archived' })
    );
    await assertSucceeds(deleteDoc(doc(d, 'groups/g1/shoppingLists/existing')));
  });

  test('上限に達したグループでは done / archived から active への変更を拒否', async () => {
    await seedGroup(FREE_LIMIT);
    await seed('groups/g1/shoppingLists/done', { status: 'done' });
    await assertFails(
      updateDoc(doc(db('alice'), 'groups/g1/shoppingLists/done'), { status: 'active' })
    );
  });
});

// 7-3. users/{id}/premiumEntitlements（本人は read のみ。書き込みは syncPremiumEntitlement Function 経由のみ）
describe('users/{id}/premiumEntitlements（本人 read のみ）', () => {
  const premiumEntitlementPath =
    'users/alice/premiumEntitlements/PremiumEntitlement_users_alice';

  test('本人 alice は read できるが write は拒否', async () => {
    await seed(premiumEntitlementPath, { userID: 'alice', isPremium: false, expiresDateTime: null });
    const d = db('alice');
    await assertSucceeds(getDoc(doc(d, premiumEntitlementPath)));
    await assertFails(
      setDoc(doc(d, premiumEntitlementPath), { userID: 'alice', isPremium: true, expiresDateTime: null })
    );
  });

  test('他人 bob は read/write 拒否', async () => {
    const d = db('bob');
    await assertFails(getDoc(doc(d, premiumEntitlementPath)));
    await assertFails(setDoc(doc(d, premiumEntitlementPath), { isPremium: true }));
  });
});

// 8. groups/{id}/shoppingLists/{id}/receipts（delete のみ不可）
describe('groups/{id}/shoppingLists/{id}/receipts（delete のみ不可）', () => {
  const receiptPath = 'groups/g1/shoppingLists/sl1/receipts/r1';

  test('メンバー alice は read/create/update できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, receiptPath), { amount: 100 })); // create
    await assertSucceeds(getDoc(doc(d, receiptPath))); // read
    await assertSucceeds(updateDoc(doc(d, receiptPath), { amount: 200 })); // update
  });

  test('メンバーでも delete は拒否', async () => {
    await seed(receiptPath, { amount: 100 });
    const d = db('alice');
    await assertFails(deleteDoc(doc(d, receiptPath)));
  });

  test('非メンバー charlie は read/create 拒否', async () => {
    const d = db('charlie');
    await assertFails(getDoc(doc(d, receiptPath)));
    await assertFails(setDoc(doc(d, receiptPath), { amount: 100 }));
  });
});

// 9. groups/{id}/shoppingLists/{id}/sourceImages（読み取りのみ。作成・削除は Admin SDK 経由）
describe('groups/{id}/shoppingLists/{id}/sourceImages（読み取りのみ）', () => {
  const sourceImagePath = 'groups/g1/shoppingLists/sl1/sourceImages/si1';

  test('メンバー alice は read できるが create/update/delete は拒否', async () => {
    await seed(sourceImagePath, {
      storagePath: 'groups/g1/shoppingLists/sl1/sourceImages/si1.jpeg',
    });
    const d = db('alice');
    await assertSucceeds(getDoc(doc(d, sourceImagePath)));
    await assertFails(
      setDoc(doc(d, 'groups/g1/shoppingLists/sl1/sourceImages/si2'), { storagePath: 'x' })
    );
    await assertFails(updateDoc(doc(d, sourceImagePath), { storagePath: 'x' }));
    await assertFails(deleteDoc(doc(d, sourceImagePath)));
  });

  test('非メンバー charlie は read 拒否', async () => {
    await seed(sourceImagePath, { storagePath: 'x' });
    const d = db('charlie');
    await assertFails(getDoc(doc(d, sourceImagePath)));
  });
});

// 10. groups/{id}/userCategoryAxes（グループ内read共有・writeは所有者のみ）
describe('groups/{id}/userCategoryAxes（グループ内read共有・writeは所有者のみ）', () => {
  const axisPath = 'groups/g1/userCategoryAxes/axis_alice';

  test('メンバーかつ所有者 alice は read/create/update/delete できる', async () => {
    const d = db('alice');
    // create は request.resource.data.userID が自分であることが条件
    await assertSucceeds(setDoc(doc(d, axisPath), { userID: 'alice', name: '軸' }));
    // read / update / delete は resource.data.userID が自分であることが条件
    await assertSucceeds(getDoc(doc(d, axisPath)));
    await assertSucceeds(updateDoc(doc(d, axisPath), { name: '軸2' }));
    await assertSucceeds(deleteDoc(doc(d, axisPath)));
  });

  test('alice が userID:bob で create すると拒否', async () => {
    const d = db('alice');
    await assertFails(
      setDoc(doc(d, 'groups/g1/userCategoryAxes/axis_bob'), { userID: 'bob', name: '軸' })
    );
  });

  test('メンバーだが非所有者 bob は alice の axis を read でき、update/delete はできない', async () => {
    await seed(axisPath, { userID: 'alice', name: '軸' });
    const d = db('bob');
    await assertSucceeds(getDoc(doc(d, axisPath)));
    await assertFails(updateDoc(doc(d, axisPath), { name: 'x' }));
    await assertFails(deleteDoc(doc(d, axisPath)));
  });

  test('現在のメンバー所有に限定した axis クエリだけを許可する', async () => {
    await seed(axisPath, { userID: 'alice', name: '軸', order: 0 });
    const axes = collection(db('bob'), 'groups/g1/userCategoryAxes');
    await assertSucceeds(
      getDocs(query(axes, where('userID', '==', 'alice'), orderBy('order')))
    );
    await assertFails(getDocs(query(axes, orderBy('order'))));
  });

  test('残存メンバー bob は削除済みメンバー alice の axis を read できない', async () => {
    await seed(axisPath, { userID: 'alice', name: '軸' });
    await seed('groups/g1', { id: 'g1', memberUserIDs: ['bob'], name: 'テストグループ' });
    await assertFails(getDoc(doc(db('bob'), axisPath)));
  });

  test('所有者 alice でも axis の userID を別ユーザーへ変更できない', async () => {
    await seed(axisPath, { userID: 'alice', name: '軸' });
    const d = db('alice');
    await assertFails(updateDoc(doc(d, axisPath), { userID: 'bob' }));
  });

  test('非メンバー charlie は所有者情報に関わらず拒否', async () => {
    await seed(axisPath, { userID: 'alice', name: '軸' });
    const d = db('charlie');
    await assertFails(getDoc(doc(d, axisPath)));
    await assertFails(
      setDoc(doc(d, 'groups/g1/userCategoryAxes/axis_charlie'), { userID: 'charlie', name: '軸' })
    );
  });
});

// 11. userCategoryAxes/{id}/categories（グループ内read共有・writeは所有者のみ）
describe('userCategoryAxes/{id}/categories（グループ内read共有・writeは所有者のみ）', () => {
  const axisPath = 'groups/g1/userCategoryAxes/axis_alice';
  const categoryPath = `${axisPath}/categories/cat1`;

  beforeEach(async () => {
    await seed(axisPath, { userID: 'alice', name: '軸', order: 0 });
  });

  test('メンバーかつ所有者 alice は read/create/update/delete できる', async () => {
    const d = db('alice');
    await assertSucceeds(setDoc(doc(d, categoryPath), { userID: 'alice', name: 'カテゴリ' }));
    await assertSucceeds(getDoc(doc(d, categoryPath)));
    await assertSucceeds(updateDoc(doc(d, categoryPath), { name: 'カテゴリ2' }));
    await assertSucceeds(deleteDoc(doc(d, categoryPath)));
  });

  test('alice が userID:bob で create すると拒否', async () => {
    const d = db('alice');
    await assertFails(
      setDoc(doc(d, `${axisPath}/categories/cat_bob`), { userID: 'bob', name: 'x' })
    );
  });

  test('メンバーだが非所有者 bob は read でき、update/delete はできない', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ' });
    const d = db('bob');
    await assertSucceeds(getDoc(doc(d, categoryPath)));
    await assertFails(updateDoc(doc(d, categoryPath), { name: 'x' }));
    await assertFails(deleteDoc(doc(d, categoryPath)));
  });

  test('所有者に限定した category クエリだけを許可する', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ', order: 0 });
    const categories = collection(db('bob'), `${axisPath}/categories`);
    await assertSucceeds(getDocs(query(categories, where('userID', '==', 'alice'))));
    await assertFails(getDocs(query(categories)));
  });

  test('残存メンバー bob は削除済みメンバー alice の category を read できない', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ' });
    await seed('groups/g1', { id: 'g1', memberUserIDs: ['bob'], name: 'テストグループ' });
    await assertFails(getDoc(doc(db('bob'), categoryPath)));
  });

  test('親 axis が削除された残存 category はメンバーでも read できない', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ' });
    await removeSeed(axisPath);
    await assertFails(getDoc(doc(db('bob'), categoryPath)));
  });

  test('所有者 alice でも category の userID を別ユーザーへ変更できない', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ' });
    const d = db('alice');
    await assertFails(updateDoc(doc(d, categoryPath), { userID: 'bob' }));
  });

  test('非メンバー charlie は拒否', async () => {
    await seed(categoryPath, { userID: 'alice', name: 'カテゴリ' });
    const d = db('charlie');
    await assertFails(getDoc(doc(d, categoryPath)));
  });
});

// 11-2. 軸の作成とカテゴリの購読の順序 (Issue #744)
describe('軸を作った直後の、その軸のカテゴリの購読', () => {
  // lib/provider/group_category.dart の groupCategories と同じ形のクエリ
  const categoriesQuery = (firestore, axisPath) =>
    query(
      collection(firestore, `${axisPath}/categories`),
      where('userID', '==', 'alice'),
      orderBy('order')
    );

  // 購読の最初の結果。通れば 'snapshot'、拒否されればエラーコードで解決する
  const firstResult = (target) =>
    new Promise((resolve) => {
      const unsubscribe = onSnapshot(
        target,
        () => {
          unsubscribe();
          resolve('snapshot');
        },
        (error) => resolve(error.code)
      );
    });

  test('軸がサーバーに無い間の購読は拒否され、軸ができても回復せず、購読し直すと通る', async () => {
    const axisPath = 'groups/g1/userCategoryAxes/axis_new';
    const d = db('alice');
    const events = [];
    await new Promise((resolve) => {
      onSnapshot(
        categoriesQuery(d, axisPath),
        () => events.push('snapshot'),
        (error) => {
          events.push(error.code);
          resolve();
        }
      );
    });
    await setDoc(doc(d, axisPath), { userID: 'alice', name: 'デフォルト', order: 0 });
    expect(await firstResult(categoriesQuery(d, axisPath))).toBe('snapshot');
    expect(events).toEqual(['permission-denied']);
  });

  // 端末側の書き込みで軸が見えた時点で購読を始めるアプリの順序。拒否されたら、軸の書き込みが
  // サーバーに届くのを待って 1 回だけ購読し直す (groupCategories と同じ)。
  test('端末側の書き込みで軸が見えた時点で購読しても、軸が届いた後に購読し直せば通る', async () => {
    for (let i = 0; i < 10; i += 1) {
      const axisPath = `groups/g1/userCategoryAxes/axis_${i}`;
      const d = db('alice');
      const axisVisible = new Promise((resolve) => {
        const unsubscribe = onSnapshot(doc(d, axisPath), (snapshot) => {
          if (snapshot.exists()) {
            unsubscribe();
            resolve(snapshot.metadata.hasPendingWrites);
          }
        });
      });
      const written = setDoc(doc(d, axisPath), { userID: 'alice', name: 'デフォルト', order: 0 });
      expect(await axisVisible).toBe(true);

      let result = await firstResult(categoriesQuery(d, axisPath));
      if (result === 'permission-denied') {
        await new Promise((resolve, reject) => {
          const unsubscribe = onSnapshot(
            doc(d, axisPath),
            { includeMetadataChanges: true },
            (snapshot) => {
              if (!snapshot.metadata.hasPendingWrites) {
                unsubscribe();
                resolve();
              }
            },
            reject
          );
        });
        result = await firstResult(categoriesQuery(d, axisPath));
      }
      expect(result).toBe('snapshot');
      await written;
    }
  });
});
