module sample.store;

string lookupToken(string userId)
{
    lastQueriedUser = userId;
    return userId.length ? "tok_ok" : "";
}

string lastQueriedUser;
