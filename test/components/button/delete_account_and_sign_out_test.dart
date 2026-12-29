import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shoppinglist/components/button/user_delete.dart';
import 'package:shoppinglist/utils/functions/firebase_function.dart';

/// 呼び出しの順序を [calls] に記録し、[response] を返す Functions。
class _FakeFirebaseFunctions extends Fake implements FirebaseFunctions {
  _FakeFirebaseFunctions({required this.calls, required this.response});

  /// Auth の fake と共有する、呼び出しの順序の記録。
  final List<String> calls;

  /// Functions が返すレスポンス。
  final Map<String, dynamic> response;

  @override
  HttpsCallable httpsCallable(String name, {HttpsCallableOptions? options}) =>
      _FakeHttpsCallable(name: name, calls: calls, response: response);
}

/// 関数名と引数を [calls] に記録する callable。
class _FakeHttpsCallable extends Fake implements HttpsCallable {
  _FakeHttpsCallable({
    required this.name,
    required this.calls,
    required this.response,
  });

  /// 呼び出される関数の名前。
  final String name;

  /// 呼び出しの順序の記録。
  final List<String> calls;

  /// 返すレスポンス。
  final Map<String, dynamic> response;

  @override
  Future<HttpsCallableResult<T>> call<T>([dynamic parameters]) async {
    calls.add('$name($parameters)');
    return _FakeHttpsCallableResult<T>(data: response as T);
  }
}

/// [data] だけを持つ Functions の結果。
class _FakeHttpsCallableResult<T> extends Fake
    implements HttpsCallableResult<T> {
  _FakeHttpsCallableResult({required this.data});

  @override
  final T data;
}

/// サインアウトを [calls] に記録する Auth。
class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  _FakeFirebaseAuth({required this.calls});

  /// Functions の fake と共有する、呼び出しの順序の記録。
  final List<String> calls;

  @override
  Future<void> signOut() async => calls.add('signOut');
}

void main() {
  group('deleteAccountAndSignOut', () {
    test('サーバーでの削除が成功した後にサインアウトする', () async {
      final calls = <String>[];

      await deleteAccountAndSignOut(
        firebaseFunctions: _FakeFirebaseFunctions(
          calls: calls,
          response: {'result': 'OK', 'data': <String, dynamic>{}},
        ),
        firebaseAuth: _FakeFirebaseAuth(calls: calls),
      );

      expect(calls, ['deleteAccount({})', 'signOut']);
    });

    test('再ログインが要る時は statusCode 401 の例外を投げ、サインアウトしない', () async {
      final calls = <String>[];

      await expectLater(
        deleteAccountAndSignOut(
          firebaseFunctions: _FakeFirebaseFunctions(
            calls: calls,
            response: {
              'result': 'NG',
              'statusCode': 401,
              'error': {'message': 'アカウントを削除するには、再ログインしてください'},
            },
          ),
          firebaseAuth: _FakeFirebaseAuth(calls: calls),
        ),
        throwsA(
          isA<FunctionsCallException>().having(
            (exception) => exception.statusCode,
            'statusCode',
            401,
          ),
        ),
      );
      expect(calls, ['deleteAccount({})']);
    });

    test('削除に失敗した時は statusCode の無い例外を投げ、サインアウトしない', () async {
      final calls = <String>[];

      await expectLater(
        deleteAccountAndSignOut(
          firebaseFunctions: _FakeFirebaseFunctions(
            calls: calls,
            response: {
              'result': 'NG',
              'error': {'message': 'アカウントの削除に失敗しました'},
            },
          ),
          firebaseAuth: _FakeFirebaseAuth(calls: calls),
        ),
        throwsA(
          isA<FunctionsCallException>()
              .having((exception) => exception.statusCode, 'statusCode', null)
              .having(
                (exception) => exception.message,
                'message',
                'アカウントの削除に失敗しました',
              ),
        ),
      );
      expect(calls, ['deleteAccount({})']);
    });
  });
}
