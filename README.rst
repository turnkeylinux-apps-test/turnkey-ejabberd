ejabberd - XMPP chat server
===========================

`ejabberd`_ is an XMPP (Jabber) server: private chat for companies, schools and
associations, with any XMPP app, for example `Gajim`_ on computers and
`Conversations`_ on Android.

This is an unofficial **test build**. Do not use it in production.

This appliance includes all the standard features in `TurnKey Core`_, and on
top of that:

- ejabberd configurations:

   - Version 26.07, installed from the Debian backports.

     **Security note**: packages from the backports **ARE NOT** updated
     automatically. To update::

        apt update && apt install ejabberd

   - Accounts, contacts and messages are stored in MariaDB.
   - Message history on the server, file upload (100 MB), group chats, push
     notifications, STUN/TURN server for calls.
   - Encrypted connections only.
   - No public registration: accounts are created by the administrator or with
     an invitation.
   - The configuration is in /etc/ejabberd/ejabberd.yml.

- SSL support out of the box: ejabberd uses the certificate of the appliance.
- Postfix MTA (bound to localhost) to allow sending of email.
- Webmin modules for configuring MySQL and Postfix.

Users
-----

From the administration page, https://example.com:5443/admin/, or from the
command line::

    ejabberdctl register anna example.com PASSWORD
    ejabberdctl generate_invite example.com
    ejabberdctl generate_invite_with_username anna example.com

An invitation is a link: whoever opens it is guided to install an app and to
create the account.

To let every user find all the others in the contact list::

    ejabberdctl srg_create all example.com Everybody "All the users" all
    ejabberdctl srg_user_add @all@ example.com all example.com

Network
-------

The domain must point to the appliance, and the certificate must be valid for
it: the first one is self-signed and the apps complain about it or refuse it.
Use Confconsole to get one from Let's Encrypt.

=================  =====================================================
Port               Use
=================  =====================================================
5222, 5223 TCP     clients
443 TCP            file upload and invitations
5269 TCP           other XMPP servers. Keep it closed for an internal chat
3478 TCP and UDP   calls (STUN and TURN)
50000-50100 UDP    calls (TURN), see turn_ipv4_address in ejabberd.yml
5443 TCP           administration. Do not open it to the Internet
=================  =====================================================

A normal web reverse proxy can only handle port 443: 5222 needs to reach the
appliance directly.

If the addresses are user\@example.com but the server has another name, add these
DNS records::

    _xmpp-client._tcp.example.com.  SRV 0 5 5222 chat.example.com.
    _xmpps-client._tcp.example.com. SRV 0 5 5223 chat.example.com.
    _xmpp-server._tcp.example.com.  SRV 0 5 5269 chat.example.com.

Privacy
-------

Messages stay on the server until they are deleted. To delete the ones older
than a year::

    ejabberdctl delete_old_mam_messages all 365

Credentials *(passwords set at first boot)*
-------------------------------------------

-  Webmin, SSH, MySQL: username **root**
-  ejabberd: username **admin@example.com** (with your domain)


.. _ejabberd: https://www.ejabberd.im/
.. _Gajim: https://gajim.org/
.. _Conversations: https://conversations.im/
.. _TurnKey Core: https://www.turnkeylinux.org/core
