// Fuzzes Shotcut's local MCP server (src/mcp): HttpServer request-line/header/Content-Length
// parsing and routing, then McpServer's Origin check and JSON-RPC handling (initialize,
// tools/list, tools/call through ToolRegistry). The server is built as upstream's
// tests/test_mcpserver.cpp builds it (SHOTCUT_MCP_NO_DEFAULT_TOOLS=1).
//
// The fuzz input is the raw bytes a local client (or a browser page doing DNS rebinding)
// sends over TCP. One QCoreApplication + McpServer listening on an ephemeral loopback port
// is created once and kept on purpose: the server keeps per-connection buffers only, which
// are dropped when the connection closes. Per input: connect, write the bytes, drain the
// single-threaded event loop until it is idle, then abort the connection and drain again so
// the server removes the connection and deletes its socket before the next input.
//
// A tools/call of shotcut_forum_search / shotcut_documentation_search makes McpServer create a
// ForumSearch (a child of the server, with its own QNetworkAccessManager) that issues an HTTPS
// request. So no search outlives its input: the application proxy points at a loopback port
// nothing listens on (the request fails with ProxyConnectionRefusedError, no DNS lookup, no
// network), and after each input the event loop is run until every ForumSearch has finished and
// been deleted (it deleteLater()s itself from its resultsReady handler).
#include <cstdint>
#include <cstdlib>

#include <QAbstractEventDispatcher>
#include <QCoreApplication>
#include <QEvent>
#include <QHostAddress>
#include <QNetworkProxy>
#include <QTcpServer>
#include <QTcpSocket>

#include "mcp/forumsearch.h"
#include "mcp/mcpserver.h"

static QCoreApplication *g_app;
static Shotcut::Mcp::McpServer *g_server;

static void drain()
{
    QAbstractEventDispatcher *d = QAbstractEventDispatcher::instance();
    // Loopback writes are delivered to the peer socket synchronously, so an idle dispatcher
    // means every readable/written notification has been handled.
    int idle = 0;
    while (idle < 2) {
        QCoreApplication::sendPostedEvents();
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        if (d->processEvents(QEventLoop::AllEvents))
            idle = 0;
        else
            ++idle;
    }
}

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv)
{
    static int qargc = 1;
    static char name[] = "fuzz_mcp_http";
    static char *qargv[] = {name, nullptr};
    (void) argc;
    (void) argv;
    g_app = new QCoreApplication(qargc, qargv);
    // A loopback port that was free a moment ago and is closed now: every outbound request is
    // refused by the "proxy" at once, so forum searches fail locally and deterministically.
    quint16 closedPort;
    {
        QTcpServer probe;
        if (!probe.listen(QHostAddress::LocalHost, 0))
            abort();
        closedPort = probe.serverPort();
    }
    QNetworkProxy::setApplicationProxy(
        QNetworkProxy(QNetworkProxy::HttpProxy, QStringLiteral("127.0.0.1"), closedPort));
    g_server = new Shotcut::Mcp::McpServer();
    if (!g_server->listen(0))
        abort();
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    QTcpSocket client;
    client.connectToHost(QHostAddress::LocalHost, g_server->boundPort());
    if (!client.waitForConnected(-1))
        abort();
    drain();
    qint64 off = 0;
    while (off < (qint64) size && client.state() == QAbstractSocket::ConnectedState) {
        qint64 n = client.write(reinterpret_cast<const char *>(data) + off, (qint64) size - off);
        if (n < 0)
            break;
        off += n;
        while (client.bytesToWrite() > 0 && client.state() == QAbstractSocket::ConnectedState) {
            client.flush();
            drain();
        }
    }
    drain();
    client.readAll();
    client.abort();
    drain();
    // Wait out any forum search this input started (see top), so none outlives the input.
    while (!g_server->findChildren<Shotcut::Mcp::ForumSearch *>().isEmpty()) {
        QAbstractEventDispatcher::instance()->processEvents(QEventLoop::WaitForMoreEvents);
        drain();
    }
    return 0;
}
