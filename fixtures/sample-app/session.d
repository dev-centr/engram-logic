module sample.session;

import sample.store;

bool validateSession(string userId)
{
    auto token = lookupToken(userId);
    if (token.length == 0)
        return false;
    sessionHits++;
    return true;
}

uint sessionHits;
