#pragma semicolon 1

#include <sourcemod>
#include <geoip>
#include <regex>
#include <multicolors>

#undef REQUIRE_PLUGIN
#tryinclude <entWatch_core>
#tryinclude <KnockbackRestrict>
#tryinclude <sourcebanschecker>
#tryinclude <PlayerManager>
#tryinclude <pulsestats>
#define REQUIRE_PLUGIN

#pragma newdecls required

#define CHARSET "utf8mb4"
#define COLLATION "utf8mb4_unicode_ci"

#define MSGLENGTH            100
#define ANNOUNCER_DELAY      1.5
#define DATABASE_NAME        "connect_announce"
#define HLSTATS_DB_NAME      "hlstatsx"
#define MAX_SQL_QUERY_LENGTH 1024
#define MAX_CHAT_LENGTH      256
#define MAX_SAYTEXT2_LENGTH  249
// The connect message waits for the rank: when PulseStats has not answered by then, it goes on without it
#define PULSESTATS_RANK_TIMEOUT 5.0

bool g_bLate = false;

char g_sDataFile[128];
char g_sCustomMessageFile[128];

/* Database connection state */
enum DatabaseState
{
	DatabaseState_Disconnected = 0,
	DatabaseState_Wait,
	DatabaseState_Connecting,
	DatabaseState_Connected,
}
DatabaseState g_DatabaseState;
DatabaseState g_Hlstatsx_DatabaseState;

Database g_hDatabase;
Database g_hHlstatsx_Database;

ConVar g_hCvar_Enabled;
ConVar g_cvQueryRetry;
ConVar g_hCvar_StorageType;
ConVar g_hCvar_UseHlstatsx;
ConVar g_hCvar_BanFormat;
ConVar g_hCvar_AuthIdType;
ConVar g_hCvar_HLXGameSv;
ConVar g_hCvar_DBConnectDelay;
ConVar g_hCvar_UsePulseStats;

char g_sJoinMessageTemplate[MAX_CHAT_LENGTH * 2] = "";
char g_sClientJoinMessage[MAXPLAYERS + 1][MAX_CHAT_LENGTH];
char g_sAuthID[MAXPLAYERS + 1][64];
int  g_iClientJoinMessageBanned[MAXPLAYERS + 1] = { -1, ... };
int  iUserID[MAXPLAYERS + 1];
int  g_iConnectLock = 0;
int  g_iSequence = 0;
int  g_iHLXLock = 0;
int  g_iHLXSequence = 0;

float RetryTime = 15.0;
bool g_bSQLite = true;

bool g_bPlayerManager = false;
bool g_bNative_PlayerManager = false;
bool g_bEntWatch = false;
bool g_bNative_EntWatch = false;
bool g_bKbRestrict = false;
bool g_bNative_KbRestrict = false;
bool g_bSbChecker = false;
bool g_bNative_SbChecker_Bans = false;
bool g_bNative_SbChecker_Comms = false;
bool g_bNative_SbChecker_Mutes = false;
bool g_bNative_SbChecker_Gags = false;
bool g_bPulseStats = false;
bool g_bNative_PulseStats = false;

// Id of the PulseStats rank request a client's connect message waits for (0 = none)
int g_iPulseStatsRequest[MAXPLAYERS + 1];

//----------------------------------------------------------------------------------------------------
// Purpose:
//----------------------------------------------------------------------------------------------------
public Plugin myinfo =
{
	name        = "Connect Announce",
	author      = "Neon + Botox + maxime1907 + .Rushaway",
	description = "Connect Announcer",
	version     = "2.7.0",
	url         = ""
}

public APLRes AskPluginLoad2(Handle hMyself, bool bLate, char[] sError, int errorSize)
{
	g_bLate = bLate;
	return APLRes_Success;
}

//----------------------------------------------------------------------------------------------------
// Purpose:
//----------------------------------------------------------------------------------------------------
public void OnPluginStart()
{
	LoadTranslations("common.phrases");
	LoadTranslations("ConnectAnnounce.phrases");

	g_hCvar_Enabled     = CreateConVar("sm_connect_announce", "1", "Should the plugin be enabled ?", FCVAR_NONE, true, 0.0, true, 1.0);
	g_hCvar_StorageType = CreateConVar("sm_connect_announce_storage", "sql", "Storage type used for connect messages [sql, local]", FCVAR_NONE, true, 0.0, true, 1.0);
	g_hCvar_UseHlstatsx = CreateConVar("sm_connect_announce_hlstatsx", "0", "Add hlstatsx informations on player connection?", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvQueryRetry 		= CreateConVar("sm_connect_announce_query_retry", "5", "How many times should the plugin retry after a fail-to-run query?", FCVAR_NONE, true, 0.0, false, 0.0);
	g_hCvar_BanFormat 	= CreateConVar("sm_connect_announce_ban_format", "0", "Formating returned bans count [0 = Count only 1 = Count only if > 0 | 2 = Count + Text]", FCVAR_NONE, true, 0.0, true, 2.0);
	g_hCvar_AuthIdType	= CreateConVar("sm_connect_announce_authid_type", "1", "AuthID type used for connect messages [0 = Engine, 1 = Steam2, 2 = Steam3, 3 = Steam64]", FCVAR_NONE, true, 0.0, true, 3.0);
	g_hCvar_HLXGameSv	= CreateConVar("sm_connect_announce_hlstatsx_table", "css-ze", "Server game code used for hlstatsx", FCVAR_NONE, true, 0.0, false, 0.0);
	g_hCvar_DBConnectDelay = CreateConVar("sm_connect_announce_db_connect_delay", "0.0", "Delay in seconds before connecting to the database (0.0 = instant, max 60.0)", FCVAR_NONE, true, 0.0, true, 60.0);
	g_hCvar_UsePulseStats = CreateConVar("sm_connect_announce_pulsestats", "0", "Take the {RANK} from PulseStats? (falls back to HLstatsX, if enabled, while PulseStats is not ready)", FCVAR_NONE, true, 0.0, true, 1.0);

	//Note: Backend will always use Steam2 AuthID for SQL storage

	RegAdminCmd("sm_joinmsg", Command_JoinMsg, ADMFLAG_CUSTOM1, "Sets a custom message which will be shown upon connecting to the server");
	RegAdminCmd("sm_resetjoinmsg", Command_ResetJoinMsg, ADMFLAG_CUSTOM1, "Resets your custom connect message");
	RegAdminCmd("sm_announce", Command_Announce, ADMFLAG_CUSTOM1, "Show your custom connect message to yourself");

	RegAdminCmd("sm_joinmsg_ban", Command_Ban, ADMFLAG_BAN, "Ban a player custom message (-1 = Unban)");

	AutoExecConfig(true);

	if (g_bLate)
	{
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i) && !IsFakeClient(i))
				OnClientAuthorized(i);
		}
	}
}

//----------------------------------------------------------------------------------------------------
// Purpose:
//----------------------------------------------------------------------------------------------------
public void OnAllPluginsLoaded()
{
	g_bEntWatch = LibraryExists("entWatch-core");
	g_bKbRestrict = LibraryExists("KnockbackRestrict");
	g_bSbChecker = LibraryExists("sourcechecker++");
	g_bPulseStats = LibraryExists("pulsestats");

	VerifyNatives();
}

public void OnLibraryRemoved(const char[] name)
{
	HandleLibraryChange(name, false);
}

public void OnLibraryAdded(const char[] name)
{
	HandleLibraryChange(name, true);
}

void HandleLibraryChange(const char[] name, bool isAdded = false)
{
	if (strcmp(name, "PlayerManager", false) == 0)
	{
		g_bPlayerManager = isAdded;
		VerifyNative_PlayerManager();
	}
	else if (strcmp(name, "entWatch-core", false) == 0)
	{
		g_bEntWatch = isAdded;
		VerifyNative_EntWatch();
	}
	else if (strcmp(name, "KnockbackRestrict", false) == 0)
	{
		g_bKbRestrict = isAdded;
		VerifyNative_KbRestrict();
	}
	else if (strcmp(name, "sourcechecker++", false) == 0)
	{
		g_bSbChecker = isAdded;
		VerifyNative_SbChecker();
	}
	else if (strcmp(name, "pulsestats", false) == 0)
	{
		g_bPulseStats = isAdded;
		VerifyNative_PulseStats();
	}
}

stock void VerifyNatives()
{
	VerifyNative_PlayerManager();
	VerifyNative_EntWatch();
	VerifyNative_KbRestrict();
	VerifyNative_SbChecker();
	VerifyNative_PulseStats();
}

stock void VerifyNative_PlayerManager()
{
	g_bNative_PlayerManager = g_bPlayerManager && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "PM_IsPlayerSteam") == FeatureStatus_Available;
}

stock void VerifyNative_EntWatch()
{
	g_bNative_EntWatch = g_bEntWatch && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "EW_GetClientBanCount") == FeatureStatus_Available;
}

stock void VerifyNative_KbRestrict()
{
	g_bNative_KbRestrict = g_bKbRestrict && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "KR_GetClientKbansNumber") == FeatureStatus_Available;
}

stock void VerifyNative_SbChecker()
{
	g_bNative_SbChecker_Bans = g_bSbChecker && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "SBPP_CheckerGetClientsBans") == FeatureStatus_Available;
	g_bNative_SbChecker_Comms = g_bSbChecker && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "SBPP_CheckerGetClientsComms") == FeatureStatus_Available;
	g_bNative_SbChecker_Mutes = g_bSbChecker && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "SBPP_CheckerGetClientsMutes") == FeatureStatus_Available;
	g_bNative_SbChecker_Gags = g_bSbChecker && CanTestFeatures() && GetFeatureStatus(FeatureType_Native, "SBPP_CheckerGetClientsGags") == FeatureStatus_Available;
}

stock void VerifyNative_PulseStats()
{
	// PulseStatsJson came with PulseStats 1.2: an older core has the library but not these natives
	g_bNative_PulseStats = g_bPulseStats && CanTestFeatures()
		&& GetFeatureStatus(FeatureType_Native, "PulseStats_IsReady") == FeatureStatus_Available
		&& GetFeatureStatus(FeatureType_Native, "RequestManager.Get") == FeatureStatus_Available
		&& GetFeatureStatus(FeatureType_Native, "PulseStatsJson.PulseStatsJson") == FeatureStatus_Available
		&& GetFeatureStatus(FeatureType_Native, "PulseStatsJson.Parse") == FeatureStatus_Available;
}

// Both connections are kept across map changes (the MySQL driver reconnects on its own),
// they are only re-established when a query reports a lost connection.
public void OnPluginEnd()
{
	// Try to disconnect correctly from the database
	DB_Disconnect();
	HlstatsxDB_Disconnect();
}

public void OnConfigsExecuted()
{
	char g_sCustomMessageFilePath[256] = "configs/connect_announce/custom-messages.cfg";
	char g_sDataFilePath[256]          = "configs/connect_announce/settings.cfg";

	BuildPath(Path_SM, g_sCustomMessageFile, sizeof(g_sCustomMessageFile), g_sCustomMessageFilePath);
	BuildPath(Path_SM, g_sDataFile, sizeof(g_sDataFile), g_sDataFilePath);

	char sStorageType[256];
	g_hCvar_StorageType.GetString(sStorageType, sizeof(sStorageType));

	if (strcmp(sStorageType, "sql", false) == 0)
	{
		float fDelay = g_hCvar_DBConnectDelay.FloatValue;
		if (fDelay > 0.0)
			CreateTimer(fDelay, Timer_DelayedDBConnect, _, TIMER_FLAG_NO_MAPCHANGE);
		else
			DB_Connect();
	}

	if (g_hCvar_UseHlstatsx.BoolValue)
	{
		HlstatsxDB_Connect();
	}

	File hFile = OpenFile(g_sDataFile, "r");
	if (hFile != null)
	{
		hFile.ReadLine(g_sJoinMessageTemplate, sizeof(g_sJoinMessageTemplate));
		TrimString(g_sJoinMessageTemplate);
		delete hFile;
	}
	else
	{
		LogError("[SM] File not found! (%s)", g_sDataFilePath);
		return;
	}
}

public void OnClientAuthorized(int client)
{
	char sSteamID[64];
	GetClientAuthId(client, AuthId_Steam2, sSteamID, sizeof(sSteamID));
	FormatEx(g_sAuthID[client], sizeof(g_sAuthID[]), "%s", sSteamID);

	iUserID[client] = GetClientUserId(client);
}

public void OnClientPostAdminCheck(int client)
{
	if (!g_hCvar_Enabled.BoolValue || IsFakeClient(client))
		return;

	char sStorageType[256];
	g_hCvar_StorageType.GetString(sStorageType, sizeof(sStorageType));

	if (strcmp(sStorageType, "local", false) == 0)
	{
		KeyValues hCustomMessageFile = new KeyValues("custom_messages");

		if (!hCustomMessageFile.ImportFromFile(g_sCustomMessageFile))
		{
			SetFailState("[ConnectAnnounce] Config file missing!");
			return;
		}

		hCustomMessageFile.Rewind();

		if (hCustomMessageFile.JumpToKey(g_sAuthID[client]))
		{
			char sBanned[16];
			hCustomMessageFile.GetString("banned", sBanned, sizeof(sBanned), "");
			int iBannedTime = StringToInt(sBanned, 10);
			if (strcmp(sBanned, "true", false) == 0)
				g_iClientJoinMessageBanned[client] = 0;
			else if (sBanned[0] != '\0')
				g_iClientJoinMessageBanned[client] = iBannedTime;

			hCustomMessageFile.GetString("message", g_sClientJoinMessage[client], sizeof(g_sClientJoinMessage[]), "");
		}

		if (hCustomMessageFile != null)
		{
			delete hCustomMessageFile;
		}

		if (g_iClientJoinMessageBanned[client] != -1)
			return;

		int iUserSerial = GetClientSerial(client);
		CreateTimer(ANNOUNCER_DELAY, DelayAnnouncer, iUserSerial, TIMER_FLAG_NO_MAPCHANGE);
	}
	else if (strcmp(sStorageType, "sql", false) == 0 && g_DatabaseState == DatabaseState_Connected)
	{
		SQLSelect_Join(client);
	}
}

public void OnClientDisconnect(int client)
{
	FormatEx(g_sAuthID[client], sizeof(g_sAuthID[]), "");
	g_sClientJoinMessage[client]       = "";
	g_iClientJoinMessageBanned[client] = -1;
	iUserID[client] = -1;
	g_iPulseStatsRequest[client] = 0;
}

//   .d8888b.   .d88888b.  888b     d888 888b     d888        d8888 888b    888 8888888b.   .d8888b.
//  d88P  Y88b d88P" "Y88b 8888b   d8888 8888b   d88888      d88888 8888b   888 888  "Y88b d88P  Y88b
//  888    888 888     888 88888b.d88888 88888b.d88888      d88P888 88888b  888 888    888 Y88b.
//  888        888     888 888Y88888P888 888Y88888P888     d88P 888 888Y88b 888 888    888  "Y888b.
//  888        888     888 888 Y888P 888 888 Y888P 888    d88P  888 888 Y88b888 888    888     "Y88b.
//  888    888 888     888 888  Y8P  888 888  Y8P  888   d88P   888 888  Y88888 888    888       "888
//  Y88b  d88P Y88b. .d88P 888   "   888 888   "   888  d8888888888 888   Y8888 888  .d88P Y88b  d88P
//   "Y8888P"   "Y88888P"  888       888 888       888 d88P     888 888    Y888 8888888P"   "Y8888P"
//

//----------------------------------------------------------------------------------------------------
// Purpose:
//----------------------------------------------------------------------------------------------------
public Action Command_JoinMsg(int client, int args)
{
	if (!g_hCvar_Enabled.BoolValue)
		return Plugin_Continue;

	if (!client)
	{
		ReplyToCommand(client, "[ConnectAnnounce] %t", "Cannot Use From Console");
		return Plugin_Handled;
	}

	char sStorageType[256];
	g_hCvar_StorageType.GetString(sStorageType, sizeof(sStorageType));

	KeyValues hCustomMessageFile = null;
	if (strcmp(sStorageType, "local", false) == 0)
	{
		hCustomMessageFile = new KeyValues("custom_messages");

		if (!hCustomMessageFile.ImportFromFile(g_sCustomMessageFile))
		{
			SetFailState("[ConnectAnnounce] Config file missing!");
			return Plugin_Handled;
		}

		hCustomMessageFile.Rewind();
	}

	if (args < 1)
	{
		if (strcmp(g_sClientJoinMessage[client], "reset", false) == 0 || strlen(g_sClientJoinMessage[client]) < 1)
			CPrintToChat(client, "[ConnectAnnounce] %t", "Join Message Not Set");
		else
			CPrintToChat(client, "[ConnectAnnounce] %t", "Join Message Current", g_sClientJoinMessage[client]);
	}
	else
	{
		char sArg[256];
		GetCmdArgString(sArg, sizeof(sArg));

		g_sClientJoinMessage[client] = sArg;

		if (strcmp(sStorageType, "local", false) == 0)
		{
			if (hCustomMessageFile.JumpToKey(g_sAuthID[client], true))
				hCustomMessageFile.SetString("message", g_sClientJoinMessage[client]);
			else
			{
				SetFailState("[ConnectAnnounce] Could not find/create Key Value!");
				return Plugin_Handled;
			}

			hCustomMessageFile.Rewind();
			hCustomMessageFile.ExportToFile(g_sCustomMessageFile);

			CPrintToChat(client, "[ConnectAnnounce] %t", "Join Message Set", g_sClientJoinMessage[client]);
		}
		else if (strcmp(sStorageType, "sql", false) == 0)
		{
			SQLInsertUpdate_JoinClient(client);
		}
	}

	if (strcmp(sStorageType, "local", false) == 0)
	{
		if (hCustomMessageFile != null)
		{
			delete hCustomMessageFile;
		}
	}

	return Plugin_Handled;
}

public Action Command_ResetJoinMsg(int client, int args)
{
	if (!g_hCvar_Enabled.BoolValue)
		return Plugin_Continue;

	if (!client)
	{
		ReplyToCommand(client, "[ConnectAnnounce] %t", "Cannot Use From Console");
		return Plugin_Handled;
	}

	char sStorageType[256];
	g_hCvar_StorageType.GetString(sStorageType, sizeof(sStorageType));

	if (strcmp(sStorageType, "local", false) == 0)
	{
		KeyValues hCustomMessageFile = new KeyValues("custom_messages");

		if (!hCustomMessageFile.ImportFromFile(g_sCustomMessageFile))
		{
			SetFailState("[ConnectAnnounce] Config file missing!");
			return Plugin_Handled;
		}

		hCustomMessageFile.Rewind();

		if (hCustomMessageFile.JumpToKey(g_sAuthID[client], true))
			hCustomMessageFile.SetString("message", "reset");

		hCustomMessageFile.Rewind();

		hCustomMessageFile.ExportToFile(g_sCustomMessageFile);

		if (hCustomMessageFile != null)
			delete hCustomMessageFile;
	}
	else if (strcmp(sStorageType, "sql", false) == 0)
	{
		g_sClientJoinMessage[client] = "reset";
		SQLInsertUpdate_JoinClient(client);
	}

	CPrintToChat(client, "{green}[ConnectAnnounce] {white}%t", "Join Message Reset");
	return Plugin_Handled;
}

public Action Command_Ban(int client, int args)
{
	if (args < 1)
	{
		CReplyToCommand(client, "{green}[SM] {default}%t", "Join Message Ban Usage");
		return Plugin_Handled;
	}

	int  iTarget;
	char sTarget[64];
	char sTime[128];
	GetCmdArg(1, sTarget, sizeof(sTarget));

	if ((iTarget = FindTarget(client, sTarget, true)) == -1)
	{
		return Plugin_Handled;
	}

	if (args > 1)
	{
		GetCmdArg(2, sTime, sizeof(sTime));
		g_iClientJoinMessageBanned[iTarget] = StringToInt(sTime, 10);
	}
	else
	{
		g_iClientJoinMessageBanned[iTarget] = 0;    // Perma ban
	}

	char sStorageType[256];
	g_hCvar_StorageType.GetString(sStorageType, sizeof(sStorageType));

	if (strcmp(sStorageType, "local", false) == 0)
	{
		KeyValues hCustomMessageFile = new KeyValues("custom_messages");

		if (!hCustomMessageFile.ImportFromFile(g_sCustomMessageFile))
		{
			SetFailState("[ConnectAnnounce] Config file missing!");
			return Plugin_Handled;
		}

		hCustomMessageFile.Rewind();

		char sBannedTime[256];
		IntToString(g_iClientJoinMessageBanned[iTarget], sBannedTime, sizeof(sBannedTime));

		if (hCustomMessageFile.JumpToKey(g_sAuthID[iTarget], true))
			hCustomMessageFile.SetString("banned", sBannedTime);
		else
		{
			LogError("[ConnectAnnounce] Could not find/create Key Value!");
			delete hCustomMessageFile;
			return Plugin_Handled;
		}

		hCustomMessageFile.Rewind();

		hCustomMessageFile.ExportToFile(g_sCustomMessageFile);

		if (hCustomMessageFile != null)
			delete hCustomMessageFile;
	}
	else if (strcmp(sStorageType, "sql", false) == 0)
	{
		if (DB_Connect())
		{
			char sQuery[MAX_SQL_QUERY_LENGTH];
			g_hDatabase.Format(sQuery, sizeof(sQuery), "UPDATE `join` SET `is_banned` = %d WHERE `steamid` = '%s';", g_iClientJoinMessageBanned[iTarget], g_sAuthID[iTarget]);

			g_hDatabase.Query(Query_ErrorCheck, sQuery);
		}
	}

	if (g_iClientJoinMessageBanned[iTarget] == -1)
		CReplyToCommand(client, "{green}[ConnectAnnounce] {white}%t", "Join Message Unbanned", iTarget);
	else
		CReplyToCommand(client, "{green}[ConnectAnnounce] {white}%t", "Join Message Banned", iTarget);
	return Plugin_Handled;
}

public Action Command_Announce(int client, int args)
{
	if (!client)
	{
		ReplyToCommand(client, "[ConnectAnnounce] %t", "Cannot Use From Console");
		return Plugin_Handled;
	}

	if (IsFakeClient(client))
		return Plugin_Handled;

	Announcer(client, -1, false);
	return Plugin_Handled;
}

//  #####   #####  #
// #     # #     # #
// #       #     # #
//  #####  #     # #
//       # #   # # #
// #     # #    #  #
//  #####   #### # #######

// HLStatsX Database
stock void HlstatsxDB_Disconnect()
{
	if (g_hHlstatsx_Database != null)
	{
		delete g_hHlstatsx_Database;
	}

	g_Hlstatsx_DatabaseState = DatabaseState_Disconnected;
}

stock bool HlstatsxDB_Connect()
{
	//PrintToServer("DB_Connect(handle %d, state %d, lock %d)", g_hHlstatsx_Database, g_Hlstatsx_DatabaseState, g_iHLXLock);

	if (g_hHlstatsx_Database != null && g_Hlstatsx_DatabaseState == DatabaseState_Connected)
		return true;

	if (g_Hlstatsx_DatabaseState == DatabaseState_Wait)
		return false;

	if (g_Hlstatsx_DatabaseState != DatabaseState_Connecting)
	{
		if (!SQL_CheckConfig(HLSTATS_DB_NAME))
		{
			LogError("Could not find \"%s\" entry in databases.cfg.", HLSTATS_DB_NAME);
			g_Hlstatsx_DatabaseState = DatabaseState_Disconnected;
			g_hCvar_UseHlstatsx.SetBool(false);
			return false;
		}

		g_Hlstatsx_DatabaseState = DatabaseState_Connecting;
		g_iHLXLock = g_iHLXSequence++;
		Database.Connect(OnHLStatsXConnect, HLSTATS_DB_NAME, g_iHLXLock);
	}

	return false;
}

public void OnHLStatsXConnect(Database db, const char[] error, any data)
{
	if (db == null)
	{
		LogError("HLStatsX: Could not connect to database: %s", error);

		// Only the current attempt may schedule the retry
		if (data == g_iHLXLock && g_Hlstatsx_DatabaseState == DatabaseState_Connecting)
			Hlstatsx_DB_ScheduleReconnect();
		return;
	}

	LogMessage("Connected to HLStatsX database.");

	//PrintToServer("GotDatabase(data: %d, lock: %d, g_h: %d, db: %d)", data, g_iHLXLock, g_hHlstatsx_Database, db);

	// If this happens to be an old connection request, ignore it.
	if (data != g_iHLXLock || (g_hHlstatsx_Database != null && g_Hlstatsx_DatabaseState == DatabaseState_Connected))
	{
		if (db)
			delete db;
		return;
	}


	g_iHLXLock = 0;
	g_Hlstatsx_DatabaseState = DatabaseState_Connected;
	g_hHlstatsx_Database = db;
}

stock bool DB_IsConnectionError(const char[] error)
{
	return StrContains(error, "Lost connection", false) != -1
		|| StrContains(error, "gone away", false) != -1
		|| StrContains(error, "Can't connect", false) != -1
		|| StrContains(error, "Broken pipe", false) != -1;
}

stock bool Hlstatsx_DB_Conn_Lost(DBResultSet db, const char[] error)
{
	// A plain SQL error must not tear the connection down
	if (db == null && DB_IsConnectionError(error))
	{
		if (g_hHlstatsx_Database != null)
		{
			LogError("Lost connection to HLStatsX DB. Reconnect after delay.");
			delete g_hHlstatsx_Database;
		}

		if (g_Hlstatsx_DatabaseState != DatabaseState_Wait && g_Hlstatsx_DatabaseState != DatabaseState_Connecting)
			Hlstatsx_DB_ScheduleReconnect();

		return true;
	}

	return false;
}

stock void Hlstatsx_DB_ScheduleReconnect()
{
	// No TIMER_FLAG_NO_MAPCHANGE: HlstatsxDB_Connect refuses to connect while in Wait,
	// a timer killed by a map change would leave the state stuck forever.
	g_Hlstatsx_DatabaseState = DatabaseState_Wait;
	CreateTimer(RetryTime, TimerHLStatsX_Reconnect);
}

public Action TimerHLStatsX_Reconnect(Handle timer, any data)
{
	Hlstatsx_DB_Reconnect();
	return Plugin_Continue;
}

stock void Hlstatsx_DB_Reconnect()
{
	// Leave Wait even when disabled, so enabling it later can connect again
	g_Hlstatsx_DatabaseState = DatabaseState_Disconnected;

	if (g_hCvar_UseHlstatsx.BoolValue == false)
		return;

	HlstatsxDB_Connect();
}

// Connect Announce Database
stock void DB_Disconnect()
{
	if (g_hDatabase != null)
	{
		delete g_hDatabase;
	}

	g_DatabaseState = DatabaseState_Disconnected;
}

stock bool DB_Connect()
{
		//PrintToServer("DB_Connect(handle %d, state %d, lock %d)", g_hDatabase, g_DatabaseState, g_iConnectLock);

	if (g_hDatabase != null && g_DatabaseState == DatabaseState_Connected)
		return true;

	// 100k connections in a minute is bad idea..
	if (g_DatabaseState == DatabaseState_Wait)
		return false;

	if (g_DatabaseState != DatabaseState_Connecting)
	{
		if (!SQL_CheckConfig(DATABASE_NAME))
			SetFailState("Could not find \"%s\" entry in databases.cfg.", DATABASE_NAME);

		g_DatabaseState = DatabaseState_Connecting;
		g_iConnectLock = g_iSequence++;
		Database.Connect(GotDatabase, DATABASE_NAME, g_iConnectLock);
	}

	return false;
}

public void GotDatabase(Database db, const char[] error, any data)
{
	// See if the connection is valid.
	if (db == null)
	{
		LogError("Connecting to database \"%s\" failed: %s", DATABASE_NAME, error);

		// Only the current attempt may schedule the retry
		if (data == g_iConnectLock && g_DatabaseState == DatabaseState_Connecting)
			DB_ScheduleReconnect();
		return;
	}

	LogMessage("Connected to database.");

	//PrintToServer("GotDatabase(data: %d, lock: %d, g_h: %d, db: %d)", data, g_iConnectLock, g_hDatabase, db);

	// If this happens to be an old connection request, ignore it.
	if (data != g_iConnectLock || (g_hDatabase != null && g_DatabaseState == DatabaseState_Connected))
	{
		if (db)
			delete db;
		return;
	}

	char sDriver[16];
	db.Driver.GetIdentifier(sDriver, sizeof(sDriver));

	if (!strncmp(sDriver, "my", 2, false))
		g_bSQLite = false;
	else
		g_bSQLite = true;

	// Set the charset once per connection, before any query is queued:
	// unlike SET NAMES it survives the driver's auto-reconnect.
	bool bCharsetSet = g_bSQLite || db.SetCharset(CHARSET);

	g_iConnectLock = 0;
	g_DatabaseState = DatabaseState_Connected;
	g_hDatabase = db;

	if (!bCharsetSet)
		DB_SetNames(db);
	DB_CreateTable(db);
}

stock bool DB_Conn_Lost(DBResultSet db, const char[] error)
{
	// A plain SQL error must not tear the connection down
	if (db == null && DB_IsConnectionError(error))
	{
		if (g_hDatabase != null)
		{
			LogError("Lost connection to DB. Reconnect after delay.");
			delete g_hDatabase;
		}

		if (g_DatabaseState != DatabaseState_Wait && g_DatabaseState != DatabaseState_Connecting)
			DB_ScheduleReconnect();

		return true;
	}

	return false;
}

stock void DB_ScheduleReconnect()
{
	// No TIMER_FLAG_NO_MAPCHANGE: DB_Connect refuses to connect while in Wait,
	// a timer killed by a map change would leave the state stuck forever.
	g_DatabaseState = DatabaseState_Wait;
	CreateTimer(RetryTime, TimerDB_Reconnect);
}

stock void DB_Reconnect()
{
	g_DatabaseState = DatabaseState_Disconnected;
	DB_Connect();
}

stock void DB_SetNames(Database db)
{
	if (g_bSQLite)
		return;

	char sQuery[MAX_SQL_QUERY_LENGTH];
	FormatEx(sQuery, sizeof(sQuery), "SET NAMES \"%s\"", CHARSET);

	db.Query(Query_ErrorCheck, sQuery);
}

stock void DB_CreateTable(Database db)
{
	char sQuery[MAX_SQL_QUERY_LENGTH];

	if (g_bSQLite)
		FormatEx(sQuery, sizeof(sQuery),
			"CREATE TABLE IF NOT EXISTS `join` ( \
			`steamid` TEXT NOT NULL, \
			`name` TEXT NOT NULL, \
			`message` TEXT, \
			`is_banned` INTEGER DEFAULT -1, \
			PRIMARY KEY(`steamid`) \
			);"
		);
	else
		FormatEx(sQuery, sizeof(sQuery),
			"CREATE TABLE IF NOT EXISTS `join` ( \
			`steamid` VARCHAR(32) NOT NULL, \
			`name` VARCHAR(32) NOT NULL, \
			`message` VARCHAR(256), \
			`is_banned` INTEGER DEFAULT -1, \
			PRIMARY KEY(`steamid`) \
			) CHARACTER SET %s COLLATE %s;"
			, CHARSET, COLLATION
		);

	db.Query(Query_ErrorCheck, sQuery);
}

public void Query_ErrorCheck(Database db, DBResultSet results, const char[] error, any data)
{
	if (DB_Conn_Lost(results, error) || error[0])
	{
		LogError("%T (%s)", "Failed to query database", LANG_SERVER, error);
	}
}

public Action TimerDB_Reconnect(Handle timer, any data)
{
	DB_Reconnect();
	return Plugin_Continue;
}

stock void SQLSelect_Join(int client, int retries = 0)
{
	if (g_DatabaseState != DatabaseState_Connected || g_hDatabase == null)
		return;

	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
		return;

	int userid = GetClientUserId(client);
	char sQuery[MAX_SQL_QUERY_LENGTH];

	g_hDatabase.Format(sQuery, sizeof(sQuery), "SELECT `message`, `is_banned` FROM `join` WHERE `steamid` = '%s';", g_sAuthID[client]);

	if (DB_Connect())
	{
		g_hDatabase.Query(OnSQLSelect_Join, sQuery, userid);
	}
	else
	{
		if (retries < g_cvQueryRetry.IntValue)
		{
			PrintToServer("[ConnectAnnounce] Failed to connect to database, retrying... (%d/%d)", retries, g_cvQueryRetry.IntValue);
			PrintToServer("[ConnectAnnounce] Query: %s", sQuery);
			CreateTimer(1.2 * (retries + 1), TimerDB_SelectJoin, ((retries + 1) << 16) | userid, TIMER_FLAG_NO_MAPCHANGE);
			return;
		}
		else
		{
			PrintToServer("[ConnectAnnounce] Failed to connect to database after %d retries, aborting", retries);
		}
	}
}

public Action TimerDB_SelectJoin(Handle timer, int data)
{
	int retries = data >> 16;
	int client = GetClientOfUserId(data & 0xFFFF);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
		return Plugin_Stop;

	SQLSelect_Join(client, retries);
	return Plugin_Stop;
}

stock void OnSQLSelect_Join(Database db, DBResultSet results, const char[] error, any data)
{
	int client = GetClientOfUserId(data);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
	{
		delete results;
		return;
	}

	if (DB_Conn_Lost(results, error) || error[0] != '\0')
	{
		LogError("%T (%s)", "Failed to query database", LANG_SERVER, error);
		delete results;
		return;
	}

	if (results.FetchRow())
	{
		results.FetchString(0, g_sClientJoinMessage[client], sizeof(g_sClientJoinMessage[]));
		g_iClientJoinMessageBanned[client] = results.FetchInt(1);
	}

	delete results;

	if (g_iClientJoinMessageBanned[client] != -1)
		return;
	int iUserSerial = GetClientSerial(client);
	CreateTimer(ANNOUNCER_DELAY, DelayAnnouncer, iUserSerial, TIMER_FLAG_NO_MAPCHANGE);
}

stock void SQLInsertUpdate_JoinClient(int client, int retries = 0)
{
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
		return;

	int userid = GetClientUserId(client);

	if (DB_Connect())
	{
		char sClientName[32];
		char sQuery[MAX_SQL_QUERY_LENGTH];

		FormatEx(sClientName, sizeof(sClientName), "%N", client);

		if (g_bSQLite)
		{
			g_hDatabase.Format(sQuery, sizeof(sQuery), "INSERT INTO `join` (`steamid`, `name`, `message`) VALUES ('%s', '%s', '%s') ON CONFLICT(`steamid`) DO UPDATE SET name=excluded.name, message=excluded.message;",
				g_sAuthID[client], sClientName, g_sClientJoinMessage[client]);
		}
		else
		{
			g_hDatabase.Format(sQuery, sizeof(sQuery), "INSERT INTO `join` (`steamid`, `name`, `message`) VALUES ('%s', '%s', '%s') ON DUPLICATE KEY UPDATE name='%s', message='%s';",
				g_sAuthID[client], sClientName, g_sClientJoinMessage[client], sClientName, g_sClientJoinMessage[client]);
		}

		g_hDatabase.Query(OnSQLInsertUpdate_Join, sQuery, userid);
	}
	else
	{
		if (retries < g_cvQueryRetry.IntValue)
		{
			PrintToServer("[ConnectAnnounce] Failed to connect to database, retrying... (%d/%d)", retries, g_cvQueryRetry.IntValue);
			PrintToServer("[ConnectAnnounce] Pending join message update for %s", g_sAuthID[client]);
			CreateTimer(1.2 * (retries + 1), TimerDB_InsertUpdateJoin, ((retries + 1) << 16) | userid, TIMER_FLAG_NO_MAPCHANGE);
			return;
		}
		else
		{
			PrintToServer("[ConnectAnnounce] Failed to connect to database after %d retries, aborting", retries);
		}
	}
}

public Action TimerDB_InsertUpdateJoin(Handle timer, int data)
{
	int retries = data >> 16;
	int client = GetClientOfUserId(data & 0xFFFF);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
		return Plugin_Stop;

	SQLInsertUpdate_JoinClient(client, retries);
	return Plugin_Stop;
}

stock void OnSQLInsertUpdate_Join(Database db, DBResultSet results, const char[] error, any data)
{
	int client = GetClientOfUserId(data);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
	{
		delete results;
		return;
	}

	if (DB_Conn_Lost(results, error) || error[0] != '\0')
	{
		LogError("%T (%s)", "Failed to query database", LANG_SERVER, error);
		CPrintToChat(client, "[ConnectAnnounce] %t", "Join Message Save Error");
		delete results;
		return;
	}

	CPrintToChat(client, "[ConnectAnnounce] %t", "Join Message Set", g_sClientJoinMessage[client]);
	delete results;
}

public void SQLSelect_HlstatsxCB2(Database db, DBResultSet results, const char[] error, any data)
{
	int client = GetClientOfUserId(data);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
	{
		delete results;
		return;
	}

	if (Hlstatsx_DB_Conn_Lost(results, error) || error[0] != '\0')
	{
		LogError("%T (%s)", "Failed to query database", LANG_SERVER, error);
		delete results;
		return;
	}

	int iRank = -1;
	if (results.FetchRow())
	{
		iRank = results.FetchInt(0);
	}

	delete results;
	Announcer(client, iRank, true);
}

public void HLX_SQLSelectplayerId(Database db, DBResultSet results, const char[] error, any data)
{
	int client = GetClientOfUserId(data);
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
	{
		delete results;
		return;
	}

	if (Hlstatsx_DB_Conn_Lost(results, error) || error[0] != '\0')
	{
		LogError("%T (%s)", "Failed to query database", LANG_SERVER, error);
		delete results;
		return;
	}

	int iPlayerId = -1;
	if (results.FetchRow())
	{
		iPlayerId = results.FetchInt(0);
	}

	delete results;

	// Player is not in the database no need to continue
	if (iPlayerId == -1)
	{
		Announcer(client, -1, true);
		return;
	}

	// The global may have been deleted by a lost connection meanwhile
	Database hlxDb = g_hHlstatsx_Database;
	if (hlxDb == null)
	{
		Announcer(client, -1, true);
		return;
	}

	static char sGamecode[64];
	g_hCvar_HLXGameSv.GetString(sGamecode, sizeof(sGamecode));

	char sQuery[MAX_SQL_QUERY_LENGTH];
	hlxDb.Format(sQuery, sizeof(sQuery),
		"SELECT (SELECT COUNT(DISTINCT skill) FROM hlstats_Players WHERE game = '%s' AND skill >= (SELECT skill FROM hlstats_Players WHERE game = '%s' AND playerid = %d)) AS rank",
		sGamecode, sGamecode, iPlayerId);
	hlxDb.Query(SQLSelect_HlstatsxCB2, sQuery, GetClientUserId(client));
}

// ######## ##     ## ##    ##  ######  ######## ####  #######  ##    ##  ######
// ##       ##     ## ###   ## ##    ##    ##     ##  ##     ## ###   ## ##    ##
// ##       ##     ## ####  ## ##          ##     ##  ##     ## ####  ## ##
// ######   ##     ## ## ## ## ##          ##     ##  ##     ## ## ## ##  ######
// ##       ##     ## ##  #### ##          ##     ##  ##     ## ##  ####       ##
// ##       ##     ## ##   ### ##    ##    ##     ##  ##     ## ##   ### ##    ##
// ##        #######  ##    ##  ######     ##    ####  #######  ##    ##  ######
public void Announcer(int client, int iRank, bool sendToAll)
{
	char sFinalMessage[MAX_CHAT_LENGTH * 2];
	static char sCountry[32];

	strcopy(sFinalMessage, sizeof(sFinalMessage), g_sJoinMessageTemplate);

	AdminId aid;

	if (StrContains(sFinalMessage, "{PLAYERTYPE}") != -1)
	{
		aid = GetUserAdmin(client);

		char sPlayerType[256] = "";

		// Admin Type
		if (GetAdminFlag(aid, Admin_Generic) || GetAdminFlag(aid, Admin_Root) || GetAdminFlag(aid, Admin_RCON) || GetAdminFlag(aid, Admin_Custom1))
		{
			bool bGroupFound = false;
			char group[64];
			int  iGroupCount = GetAdminGroupCount(aid);
			for (int i = 0; i < iGroupCount; i++)
			{
				GroupId gid = GetAdminGroup(aid, i, group, sizeof(group));
				if (gid != INVALID_GROUP_ID && (GetAdmGroupAddFlag(gid, Admin_Generic) || GetAdmGroupAddFlag(gid, Admin_Root) || GetAdmGroupAddFlag(gid, Admin_RCON)))
				{
					sPlayerType = group;
					bGroupFound = true;
					break;
				}
				else if (gid != INVALID_GROUP_ID && GetAdmGroupAddFlag(gid, Admin_Custom1))
				{
					sPlayerType = group;
					bGroupFound = true;
				}
			}

			if (!bGroupFound)
			{
				if (GetAdminFlag(aid, Admin_Root))
					sPlayerType = "Community Manager";
				else if (GetAdminFlag(aid, Admin_RCON))
					sPlayerType = "Server Manager";
				else if (GetAdminFlag(aid, Admin_Generic))
					sPlayerType = "Admin";
				else if (GetAdminFlag(aid, Admin_Custom1))
					sPlayerType = "VIP";
			}
		}

		// Player Type
		if (!sPlayerType[0])
		{
			if (GetAdminFlag(aid, Admin_Custom5))
				sPlayerType = "Supporter";
			else if (GetAdminFlag(aid, Admin_Custom6))
				sPlayerType = "Member";
			else
				sPlayerType = "Player";
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{PLAYERTYPE}", sPlayerType);
	}

	if (StrContains(sFinalMessage, "{RANK}") != -1)
	{
		char sBuffer[16];
		if (iRank != -1)
			Format(sBuffer, sizeof(sBuffer), "#%d", iRank);

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{RANK}", sBuffer);
	}

#if defined _PlayerManager_included
	if (StrContains(sFinalMessage, "{NOSTEAM}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_PlayerManager && !PM_IsPlayerSteam(client))
			Format(sBuffer, sizeof(sBuffer), " <NoSteam>");

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{NOSTEAM}", sBuffer);
	}
#endif

#if defined _entWatch_included
	if (StrContains(sFinalMessage, "{EBANS}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_EntWatch)
		{
			int iEntWatch = EW_GetClientBanCount(client);
			if (iEntWatch < 0)
				iEntWatch = 0;
			FormatBanCount(sBuffer, sizeof(sBuffer), iEntWatch, "EBans");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{EBANS}", sBuffer);
	}
#endif

#if defined _KnockbackRestrict_included_
	if (StrContains(sFinalMessage, "{KBANS}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_KbRestrict)
		{
			int iKbans = KR_GetClientKbansNumber(client);
			FormatBanCount(sBuffer, sizeof(sBuffer), iKbans, "KBans");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{KBANS}", sBuffer);
	}
#endif

#if defined _sourcebanschecker_included
	if (StrContains(sFinalMessage, "{BANS}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_SbChecker_Bans)
		{
			int iSbans = SBPP_CheckerGetClientsBans(client);
			FormatBanCount(sBuffer, sizeof(sBuffer), iSbans, "Bans");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{BANS}", sBuffer);
	}

	if (StrContains(sFinalMessage, "{COMMS}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_SbChecker_Comms)
		{
			int iComms = SBPP_CheckerGetClientsComms(client);
			FormatBanCount(sBuffer, sizeof(sBuffer), iComms, "Comms");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{COMMS}", sBuffer);
	}

	if (StrContains(sFinalMessage, "{MUTES}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_SbChecker_Mutes)
		{
			int iMutes = SBPP_CheckerGetClientsMutes(client);
			FormatBanCount(sBuffer, sizeof(sBuffer), iMutes, "Mutes");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{MUTES}", sBuffer);
	}

	if (StrContains(sFinalMessage, "{GAGS}") != -1)
	{
		char sBuffer[16];
		if (g_bNative_SbChecker_Gags)
		{
			int iGags = SBPP_CheckerGetClientsGags(client);
			FormatBanCount(sBuffer, sizeof(sBuffer), iGags, "Gags");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{GAGS}", sBuffer);
	}
#endif

	if (StrContains(sFinalMessage, "{STEAMID}") != -1)
	{
		char sBuffer[32];
		AuthIdType authType = view_as<AuthIdType>(g_hCvar_AuthIdType.IntValue);

		if (authType == AuthId_Steam2)
			Format(sBuffer, sizeof(sBuffer), "%s", g_sAuthID[client]);
		else
			GetClientAuthId(client, authType, sBuffer, sizeof(sBuffer));

		if (authType == AuthId_Steam3)
		{
			ReplaceString(sBuffer, sizeof(sBuffer), "[", "");
			ReplaceString(sBuffer, sizeof(sBuffer), "]", "");
		}

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{STEAMID}", sBuffer);
	}

	if (StrContains(sFinalMessage, "{NAME}") != -1)
	{
		char sPlayerName[64];
		GetClientName(client, sPlayerName, sizeof(sPlayerName));
		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{NAME}", sPlayerName);
	}

	if (StrContains(sFinalMessage, "{COUNTRY}") != -1)
	{
		char  sCountryColor[64] = "";
		Regex regexHEX          = new Regex("{COUNTRY_COLOR:(#?)([A-Fa-f0-9]{6})}");
		Regex regexColor        = new Regex("{COUNTRY_COLOR:([a-z-A-Z]+)}");

		if ((regexHEX.Match(sFinalMessage) >= 1 && regexHEX.GetSubString(0, sCountryColor, sizeof(sCountryColor)))
			|| (regexColor.Match(sFinalMessage) >= 1 && regexColor.GetSubString(0, sCountryColor, sizeof(sCountryColor))))
		{
			ReplaceString(sFinalMessage, sizeof(sFinalMessage), sCountryColor, "");
			char[] sTagCountryColor = "{COUNTRY_COLOR:";
			int iStartPos           = strlen(sTagCountryColor);
			Format(sCountryColor, sizeof(sCountryColor), "%s", sCountryColor[iStartPos - 1]);
			sCountryColor[0] = '{';
		}

		char sIP[64], sBuffer[128];
		GetClientIP(client, sIP, sizeof(sIP));
		if (GeoipCountry(sIP, sCountry, sizeof(sCountry)) && strcmp("", sCountry, false) != 0)
			Format(sBuffer, sizeof(sBuffer), " from %s%s{default}", sCountryColor, sCountry);

		ReplaceString(sFinalMessage, sizeof(sFinalMessage), "{COUNTRY}", sBuffer);

		delete regexHEX;
		delete regexColor;
	}

	int baseLength = strlen(sFinalMessage);
	static bool bLoggedLengthError = false;
	if (baseLength > MAX_SAYTEXT2_LENGTH)
	{
		sFinalMessage[MAX_SAYTEXT2_LENGTH] = '\0';
		baseLength = MAX_SAYTEXT2_LENGTH;
		if (!bLoggedLengthError)
		{
			LogError("Announcement truncated to fit chat limit. Shorten the base template, player name, or country text.");
			bLoggedLengthError = true;
		}
	}

	if (CheckCommandAccess(client, "sm_joinmsg", ADMFLAG_CUSTOM1) && strcmp(g_sClientJoinMessage[client], "reset", false) != 0 && g_iClientJoinMessageBanned[client] == -1)
	{
		char sSafeJoinMessage[MAX_CHAT_LENGTH];
		strcopy(sSafeJoinMessage, sizeof(sSafeJoinMessage), g_sClientJoinMessage[client]);

		int availableLength = MAX_SAYTEXT2_LENGTH - baseLength;
		if (availableLength <= 1)
		{
			CPrintToChat(client, "{green}[ConnectAnnounce] %t", "Join Message Skipped");
		}
		else
		{
			int joinMaxLength = availableLength - 1;
			if (strlen(sSafeJoinMessage) > joinMaxLength)
			{
				sSafeJoinMessage[joinMaxLength] = '\0';
				CPrintToChat(client, "{green}[ConnectAnnounce] %t", "Join Message Truncated");
			}

			Format(sFinalMessage, sizeof(sFinalMessage), "%s %s", sFinalMessage, sSafeJoinMessage);
		}
	}

	if (sendToAll)
		CPrintToChatAll("%s", sFinalMessage);
	else
		CPrintToChat(client, "%s", sFinalMessage);
}

stock void FormatBanCount(char[] sOutput, int iOutputSize, int banCount, char[] sInput)
{
	switch (g_hCvar_BanFormat.IntValue)
	{
		case 1: // Only count if > 0
			if (banCount < 1)
				Format(sOutput, iOutputSize, "");
			else
				Format(sOutput, iOutputSize, "%d", banCount);
		case 2: // Count + Text
			Format(sOutput, iOutputSize, "%d %s", banCount, sInput);
		default: // Only count
			Format(sOutput, iOutputSize, "%d", banCount);
	}
}

public Action DelayAnnouncer(Handle timer, any serialClient)
{
	int client = GetClientFromSerial(serialClient);

	if (client == 0 || IsFakeClient(client))
		return Plugin_Stop;

#if defined _pulsestats_included
	if (PulseStatsRank_Request(client))
		return Plugin_Stop;
#endif

	Hlstatsx_RequestRank(client);
	return Plugin_Stop;
}

// Announces the client with their HLstatsX rank, or without a rank when HLstatsX is off or unreachable
void Hlstatsx_RequestRank(int client)
{
	if (g_hCvar_UseHlstatsx.BoolValue == false || g_hHlstatsx_Database == null || g_Hlstatsx_DatabaseState != DatabaseState_Connected)
	{
		Announcer(client, -1, true);
	}
	else
	{
		static char sAuth[32];
		strcopy(sAuth, sizeof(sAuth), g_sAuthID[client][8]);

		static char sGamecode[64];
		g_hCvar_HLXGameSv.GetString(sGamecode, sizeof(sGamecode));

		char sQuery[255];
		g_hHlstatsx_Database.Format(sQuery, sizeof(sQuery), "SELECT playerId FROM hlstats_PlayerUniqueIds WHERE uniqueId = '%s' AND game = '%s' LIMIT 1", sAuth, sGamecode);
		g_hHlstatsx_Database.Query(HLX_SQLSelectplayerId, sQuery, iUserID[client]);
	}
}

#if defined _pulsestats_included
// Asks PulseStats for the client's rank, the one the server ranks players by (the same as !top and the website).
// False when PulseStats is off, absent or not connected, or the request could not be sent: the caller falls back.
bool PulseStatsRank_Request(int client)
{
	if (!g_hCvar_UsePulseStats.BoolValue || !g_bNative_PulseStats || !PulseStats_IsReady())
		return false;

	char sTarget[32];
	if (!PulseStats_GetClientId(client, sTarget, sizeof(sTarget)))
		return false;

	PulseStatsJson request = new PulseStatsJson();
	request.SetString("type", "rank");
	request.SetString("entity_type", "player");
	request.SetString("target_name", sTarget);

	// PulseStats_SendJson closes the request, sent or not
	int userid = GetClientUserId(client);
	int requestId = PulseStats_SendJson("get", request, PulseStatsRank_OnReply, userid);
	if (requestId == 0)
		return false;

	g_iPulseStatsRequest[client] = requestId;

	DataPack pack;
	CreateDataTimer(PULSESTATS_RANK_TIMEOUT, PulseStatsRank_Timeout, pack, TIMER_FLAG_NO_MAPCHANGE);
	pack.WriteCell(userid);
	pack.WriteCell(requestId);
	return true;
}

public void PulseStatsRank_OnReply(int request_id, bool success, const char[] response, any userid)
{
	int client = GetClientOfUserId(userid);
	// The player left, or the timeout already announced them
	if (client <= 0 || !IsClientInGame(client) || g_iPulseStatsRequest[client] != request_id)
		return;

	g_iPulseStatsRequest[client] = 0;

	PulseStatsJson reply = success ? PulseStatsJson.Parse(response) : null;
	PulseStatsJson result = reply != null ? reply.GetObject("data") : null;
	if (result == null)
	{
		// An error or a lost connection: the same as PulseStats being off
		PulseStats_CloseJson(reply);
		Hlstatsx_RequestRank(client);
		return;
	}

	// position is null for a player who hides their rank and for one with no value yet: no rank for either
	int iRank = result.GetType("position") == PulseStatsJson_Int ? result.GetInt("position") : -1;
	PulseStats_CloseJson(reply);

	Announcer(client, iRank > 0 ? iRank : -1, true);
}

public Action PulseStatsRank_Timeout(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	int requestId = pack.ReadCell();

	// Already answered, or the player left
	if (client <= 0 || !IsClientInGame(client) || g_iPulseStatsRequest[client] != requestId)
		return Plugin_Stop;

	// Too late now: a reply that still comes is ignored
	g_iPulseStatsRequest[client] = 0;
	Hlstatsx_RequestRank(client);
	return Plugin_Stop;
}
#endif

public Action Timer_DelayedDBConnect(Handle timer, any data)
{
	DB_Connect();
	return Plugin_Stop;
}
