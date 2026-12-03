#include "utils/PasswordHasher.h"

#include <QObject>
#include <QRegularExpression>
#include <QString>
#include <QTest>

using mw::PasswordHasher;

class TestPasswordHasher : public QObject
{
    Q_OBJECT
private slots:
    void hashHasFiveParts_andVerifyRoundTrips();
    void verifyRejectsWrongPassword();
    void twoHashesOfSamePasswordDiffer();
    void isValidRejectsMalformed();
};

void TestPasswordHasher::hashHasFiveParts_andVerifyRoundTrips()
{
    const QString pw     = QStringLiteral("correct horse battery staple");
    const QString stored = PasswordHasher::hash(pw);

    // pbkdf2$sha256$100000$<b64 salt>$<b64 hash>
    const QRegularExpression re(
        QStringLiteral("^pbkdf2\\$sha256\\$100000\\$[A-Za-z0-9+/]+\\$[A-Za-z0-9+/]+$"));
    QVERIFY2(re.match(stored).hasMatch(),
             qUtf8Printable(QStringLiteral("unexpected stored shape: ") + stored));
    QVERIFY(PasswordHasher::isValid(stored));
    QVERIFY(PasswordHasher::verify(pw, stored));
}

void TestPasswordHasher::verifyRejectsWrongPassword()
{
    const QString stored = PasswordHasher::hash(QStringLiteral("demo1234"));
    QVERIFY(!PasswordHasher::verify(QStringLiteral("demo12345"), stored));
    QVERIFY(!PasswordHasher::verify(QStringLiteral(""),           stored));
    QVERIFY(!PasswordHasher::verify(QStringLiteral("DEMO1234"),   stored));
}

void TestPasswordHasher::twoHashesOfSamePasswordDiffer()
{
    const QString pw = QStringLiteral("demo1234");
    const QString a  = PasswordHasher::hash(pw);
    const QString b  = PasswordHasher::hash(pw);
    QVERIFY(a != b);                            // different salts
    QVERIFY(PasswordHasher::verify(pw, a));
    QVERIFY(PasswordHasher::verify(pw, b));
}

void TestPasswordHasher::isValidRejectsMalformed()
{
    QVERIFY(!PasswordHasher::isValid(QString()));
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("not-a-hash")));
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("pbkdf2$sha256$100000$salt"))); // 4 parts
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("bcrypt$sha256$100000$AAAA$BBBB"))); // wrong algo
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("pbkdf2$sha512$100000$AAAA$BBBB"))); // wrong digest
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("pbkdf2$sha256$abc$AAAA$BBBB")));    // bad iters
    QVERIFY(!PasswordHasher::isValid(QStringLiteral("pbkdf2$sha256$0$AAAA$BBBB")));      // zero iters
}

QTEST_APPLESS_MAIN(TestPasswordHasher)
#include "tst_password_hasher.moc"
