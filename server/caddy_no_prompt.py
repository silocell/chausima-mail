# Chausima Mail: no Safari "Sign in - mail.chausima.com requires a username and password" pop-up.
# When the mail server turns a request down, it asks the browser to show its own sign-in box (WWW-Authenticate).
# On iPhone and iPad, Safari then remembers whatever is typed there and quietly sends it with every later request,
# in place of the password the Mail page sends - so one wrong or old entry breaks Mail on that device for good.
# The Mail page handles a turned-down sign-in itself, so for its requests (/jmap...) that header is removed.
# Mail apps (IMAP, CalDAV/CardDAV under /dav) are not affected.
import sys; p=sys.argv[1]; s=open(p).read()
if 'chausima-mail-noprompt' in s: print("Caddy: no-prompt already done"); sys.exit()
add='''\t# chausima-mail-noprompt
\t@cmjmap path /jmap*
\theader @cmjmap -WWW-Authenticate
'''
a='\t@page path / /index.html\n'
assert s.count(a)==1, "couldn't find the Mail page block"
s=s.replace(a, add+a); open(p,'w').write(s); print("Caddy: no sign-in pop-up for the Mail page")
