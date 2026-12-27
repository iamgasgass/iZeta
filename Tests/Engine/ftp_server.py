"""Server FTP/FTPS locale per i test: ftp_server.py cartella porta [certificato.pem]"""
import sys

from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler, TLS_FTPHandler
from pyftpdlib.servers import FTPServer

root, port = sys.argv[1], int(sys.argv[2])
users = DummyAuthorizer()
users.add_user("prova", "segreta", root, perm="elradfmwMT")
handler = TLS_FTPHandler if len(sys.argv) > 3 else FTPHandler
if len(sys.argv) > 3:
    handler.certfile = sys.argv[3]
    handler.tls_control_required = True
    handler.tls_data_required = True
handler.authorizer = users
FTPServer(("127.0.0.1", port), handler).serve_forever()
