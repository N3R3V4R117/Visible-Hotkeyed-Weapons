#include <cstdlib>
#include <cwctype>
#include <filesystem>
#include <fstream>
#include <string>
#include <atomic>
#include <utility>

#include <DynamicOutput/Output.hpp>
#include <Mod/CppUserModBase.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/FString.hpp>
#include <Unreal/NameTypes.hpp>
#include <Unreal/Property/FObjectProperty.hpp>
#include <Unreal/Property/FStructProperty.hpp>
#include <Unreal/UFunction.hpp>
#include <Unreal/UFunctionStructs.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UScriptStruct.hpp>
#include <Unreal/UStruct.hpp>

namespace VisibleHotkeyedWeaponsIdentity
{
using namespace RC;
using namespace RC::Unreal;

static std::filesystem::path bridge_path()
{
    const auto* profile = _wgetenv(L"USERPROFILE");
    const std::filesystem::path base = profile ? profile : L".";
    return base / L"Documents" / L"My Games" / L"Oblivion Remastered" /
           L"Saved" / L"VisibleHotkeyedWeapons.bridge";
}

static std::wstring sanitize(const FString& value)
{
    const auto* text = value.GetCharArray();
    if (!text) return {};
    std::wstring result;
    for (const wchar_t ch : std::wstring_view{text})
    {
        if ((ch >= L'a' && ch <= L'z') || (ch >= L'A' && ch <= L'Z') ||
            (ch >= L'0' && ch <= L'9') || ch == L'.' || ch == L'_' || ch == L'-')
        {
            result.push_back(static_cast<wchar_t>(std::towlower(ch)));
        }
        else
        {
            result.push_back(L'_');
        }
    }
    while (!result.empty() && result.back() == L'_') result.pop_back();
    return result;
}

static void publish(std::wstring_view action, std::wstring_view key)
{
    static std::atomic<unsigned long long> sequence{0};
    const auto destination = bridge_path();
    const auto temporary = destination.wstring() + L".tmp";
    std::wofstream file{temporary, std::ios::trunc};
    if (!file) return;
    file << action << L'\t' << key << L'\t' << ++sequence << L'\n';
    file.close();
    std::error_code error;
    std::filesystem::remove(destination, error);
    error.clear();
    std::filesystem::rename(temporary, destination, error);
    if (!error)
    {
        Output::send<LogLevel::Verbose>(STR("[VisibleHotkeyedWeaponsIdentity] {} {}\n"),
                                       action, key);
    }
}

static FString* string_parameter(UnrealScriptFunctionCallableContext& context,
                                 const wchar_t* name)
{
    auto* function = context.TheStack.Node();
    auto* locals = context.TheStack.Locals();
    if (!function || !locals) return nullptr;
    auto* property = function->FindProperty(FName{name});
    return property ? property->ContainerPtrToValuePtr<FString>(locals) : nullptr;
}

static UObject* object_parameter(UnrealScriptFunctionCallableContext& context,
                                 const wchar_t* name)
{
    auto* function = context.TheStack.Node();
    auto* locals = context.TheStack.Locals();
    if (!function || !locals) return nullptr;
    auto* property = function->FindProperty(FName{name});
    if (!property) return nullptr;
    auto** value = property->ContainerPtrToValuePtr<UObject*>(locals);
    return value ? *value : nullptr;
}

static FString* save_slot_from_object(UObject* save_game)
{
    if (!save_game) return nullptr;
    auto* details_property = save_game->GetPropertyByName(L"SaveGameDetails");
    auto* details_struct_property = CastField<FStructProperty>(details_property);
    if (!details_struct_property) return nullptr;
    auto* details = details_property->ContainerPtrToValuePtr<void>(save_game);
    auto* details_struct = details_struct_property->GetStruct();
    if (!details || !details_struct) return nullptr;
    auto* slot_property = details_struct->FindProperty(FName{L"SlotName"});
    return slot_property ? slot_property->ContainerPtrToValuePtr<FString>(details) : nullptr;
}

class IdentityMod final : public CppUserModBase
{
public:
    IdentityMod()
    {
        ModName = STR("VisibleHotkeyedWeaponsIdentity");
        ModVersion = STR("0.1.0");
        ModAuthors = STR("N3R3V4R");
        ModDescription = STR("Native save identity bridge for Visible Hotkeyed Weapons");
    }

    auto on_unreal_init() -> void override
    {
        UObjectGlobals::RegisterHook(
            STR("/Script/Altar.VSaveLoadMenuViewModel:RegisterSendClickedItem"),
            [](UnrealScriptFunctionCallableContext& context, void*) {
                auto* slot = string_parameter(context, L"SaveSlotName");
                if (!slot) return;
                const auto key = sanitize(*slot);
                if (key.empty()) return;
                bool is_save = false;
                if (context.Context)
                {
                    if (auto* value = context.Context->GetValuePtrByPropertyName<bool>(L"bIsSaveMenu"))
                    {
                        is_save = *value;
                    }
                }
                publish(is_save ? L"pending-save" : L"load", key);
            },
            nullptr,
            nullptr);

        const auto save_complete = [](UnrealScriptFunctionCallableContext& context, void*) {
            auto* save_game = object_parameter(context, L"SaveGame");
            auto* slot = save_slot_from_object(save_game);
            if (!slot) return;
            const auto key = sanitize(*slot);
            if (!key.empty()) publish(L"save", key);
        };

        UObjectGlobals::RegisterHook(
            STR("/Script/Altar.VAltarTelemetrySubsystem:OnSaveComplete"),
            save_complete,
            nullptr,
            nullptr);
        UObjectGlobals::RegisterHook(
            STR("/Script/Altar.VAltarSaveSystem:OnAsyncSaveComplete_Delegate"),
            save_complete,
            nullptr,
            nullptr);

        UObjectGlobals::RegisterHook(
            STR("/Script/Altar.VMainMenuViewModel:PrepareLoadingScreenContextOnNewGame"),
            [](UnrealScriptFunctionCallableContext&, void*) { publish(L"new", L""); },
            nullptr,
            nullptr);

        Output::send<LogLevel::Verbose>(
            STR("[VisibleHotkeyedWeaponsIdentity] native bridge initialized\n"));
    }
};
}

#define MOD_EXPORT __declspec(dllexport)
extern "C"
{
MOD_EXPORT RC::CppUserModBase* start_mod()
{
    return new VisibleHotkeyedWeaponsIdentity::IdentityMod();
}

MOD_EXPORT void uninstall_mod(RC::CppUserModBase* mod)
{
    delete mod;
}
}
