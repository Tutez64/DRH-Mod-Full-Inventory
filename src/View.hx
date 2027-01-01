package mods.full_inventory;

import account.ChestInfo;
import account.InventoryBaseInfo;
import account.ItemInfo;
import brain.utils.TextUtil;
import facade.DBFacade;
import facade.GameMasterLocale;
import openfl.Vector;
import openfl.display.MovieClip;
import openfl.text.TextField;
import uI.inventory.UIInventory;
import uI.inventory.chests.ChestInfoCard;

/**
 * One inventory's fix. The game rebuilds its weapon list, a new `Vector`, on each account change; a new
 * one is stacked in place, so every reader of the list (pages, selection, the new-item badge) sees the
 * stacks. The game then shows its page clamped to the storage limit's pages: the page shown before is
 * put back, the town's from one visit to the next as the game does.
 *
 * The game's `displayCategoryPage` throws on a page that starts past the storage limit: hiding the slot
 * frames past it, from the last one down, it reaches index -1. Frames off the stage, appended to its
 * list, keep that index above 0, so the game shows every page itself; it then hides the wrong frames,
 * and the right ones are set here, on every tab.
 */
@:privateAccess
class View {
	static inline final PER_PAGE = 15;

	/** How far `roomy` raises the storage limit: more than any chest or weapon needs. */
	static inline final RAISED = 10000;

	/** The list last stacked. */
	var weapons:Vector<InventoryBaseInfo>;

	/** The weapon tab's page shown last frame, -1 before the first. */
	var page:Int = -1;

	var inventory:UIInventory;

	/** What the weapon storage holds and its limit, left of the Add Storage button. */
	var usage:TextField;

	/** The callbacks `openWhenFull` set, so each is wrapped once. */
	var ours:Array<Dynamic> = [];

	public function new(inventory:UIInventory) {
		this.inventory = inventory;
	}

	public function fix():Void {
		var list:Vector<InventoryBaseInfo> = cast inventory.mCategorizedItems.itemFor("WEAPON");
		if (list == null)
			return;
		var rebuilt = list != weapons;
		if (rebuilt) {
			weapons = list;
			stack(list);
		}
		var limit = Std.int(inventory.mDBFacade.dbAccountInfo.inventoryLimitWeapons);
		var pages = Std.int(Math.max(1, Math.max(Math.ceil(limit / PER_PAGE), Math.ceil(shownBefore(weapons.length) / PER_PAGE))));
		// On every tab: the game can jump to a weapon from another.
		pad(pages * PER_PAGE - limit);
		if (inventory.mCurrentTab == "WEAPON")
			paginate(rebuilt, pages);
		decorate();
		showUsage();
		openWhenFull();
		unequipWhenFull();
		countOnCards();
	}

	/**
	 * Gives an equipped weapon's card its Unequip button with a full storage: the game leaves it out,
	 * though dragging the weapon to the storage unequips it. The game sets the button up again, the
	 * storage limit raised, then links the card anew for the keys and the controller to reach it.
	 */
	function unequipWhenFull():Void {
		var card = inventory.mInfoCard;
		if (card == null || card.mEquipButton == null || card.mEquipButton.visible)
			return;
		var item = Std.downcast(card.mInfo, ItemInfo);
		if (item == null || item.avatarId == 0)
			return;
		roomy(inventory.mDBFacade, function() card.mWeaponCard.setupEquipButton(item));
		inventory.setupInfoCardMenuNavigation();
	}

	/**
	 * The chest card's title, the chest's name and its count, as `decorate` counts it: the game counts the
	 * stack of 99 the slot shows, not the chests of the kind the mod stacks there.
	 */
	function countOnCards():Void {
		var account = inventory.mDBFacade.dbAccountInfo.inventoryInfo;
		for (card in [inventory.mChestCard, inventory.mConsumableChestCard]) {
			var chest = card == null ? null : card.mChestInfo;
			if (chest == null || chest.isFromDungeonSummary() || chest.gmChestInfo == null)
				continue;
			var label = Std.downcast(card.mChestCardMC.getChildByName("label"), TextField);
			if (label == null)
				continue;
			var name = GameMasterLocale.getGameMasterSubString("CHEST_NAME", chest.gmChestInfo.Rarity);
			var count = Std.int(account.chestCountOfType(chest.gmId));
			var text = count > 1 ? name + " x" + count : name;
			if (StringTools.rtrim(label.text) != text)
				TextUtil.setText(label, text);
		}
	}

	/**
	 * Lets a chest open, or be kept at the end of a dungeon, with a full storage, as before 1.0: the game
	 * then asks for a free slot, unless the chest goes to a stack of 99 that is not full. Its checks read
	 * the storage limit, raised while the chest cards' callbacks run (`roomy`); the server still decides.
	 */
	function openWhenFull():Void {
		var facade = inventory.mDBFacade;
		for (card in [inventory.mChestCard, inventory.mConsumableChestCard]) {
			if (card == null)
				continue;
			card.mOpenChestCallback = roomyCallback(facade, card.mOpenChestCallback, true, ours);
			card.mOpenChestCallbackDS = roomyCallback(facade, card.mOpenChestCallbackDS, true, ours);
			card.mKeepChestCallbackDS = roomyCallback(facade, card.mKeepChestCallbackDS, true, ours);
		}
	}

	/**
	 * `callback`, taking one argument or none, run by `roomy`; as it is when it is one of `ours`, the
	 * callbacks already wrapped, to which the wrapper is added.
	 */
	public static function roomyCallback(facade:DBFacade, callback:Dynamic, takesArgument:Bool, ours:Array<Dynamic>):Dynamic {
		if (callback == null || ours.indexOf(callback) >= 0)
			return callback;
		var wrapper:Dynamic = takesArgument ? function(value:Dynamic):Void {
			roomy(facade, function() callback(value));
		} : function():Void {
			roomy(facade, function() callback());
		};
		ours.push(wrapper);
		return wrapper;
	}

	/** Runs `run` with the storage limit raised, so that the game's checks for a free slot pass. */
	static function roomy(facade:DBFacade, run:Void->Void):Void {
		var storage = facade.dbAccountInfo.inventoryInfo;
		var limit = storage.mStorageLimitWeapon;
		storage.mStorageLimitWeapon = limit + RAISED;
		try {
			run();
		} catch (e:Dynamic) {
			storage.mStorageLimitWeapon = limit;
			throw e;
		}
		storage.mStorageLimitWeapon = limit;
	}

	/**
	 * The storage as the game counts it, to know how much to clear: unequipped weapons and chest stacks,
	 * against the limit. Past it, the server refuses what needs room, such as an ascension.
	 */
	function showUsage():Void {
		var button = inventory.mAddStorageButton;
		if (button == null || button.root.parent == null)
			return;
		if (usage == null) {
			var style = button.label;
			usage = new TextField();
			usage.embedFonts = style.embedFonts;
			usage.defaultTextFormat = style.defaultTextFormat;
			usage.filters = style.filters;
			usage.selectable = false;
			usage.mouseEnabled = false;
		}
		if (usage.parent != button.root.parent)
			button.root.parent.addChild(usage);
		usage.visible = button.visible;
		if (!usage.visible)
			return;
		var account = inventory.mDBFacade.dbAccountInfo.inventoryInfo;
		var text = Std.int(account.unequippedWeaponCount) + " / " + Std.int(account.storageLimitWeapon);
		if (usage.text != text) {
			usage.text = text;
			usage.width = usage.textWidth + 4;
			usage.height = usage.textHeight + 4;
		}
		var bounds = button.root.getBounds(button.root.parent);
		usage.x = bounds.left - 8 - usage.width;
		usage.y = bounds.top + (bounds.height - usage.height) / 2;
	}

	function paginate(rebuilt:Bool, pages:Int):Void {
		var pagination = inventory.mPagination;
		if (Std.int(pagination.numPages) != pages) {
			pagination.numPages = pages;
			pagination.visible = pages > 1;
		}
		var wanted = Std.int(inventory.mCurrentPage);
		if (rebuilt) {
			// A weapon just revealed was jumped to by its place before stacking: its page is now another.
			var selected = inventory.mSelectedItemInfo;
			var index = Std.isOfType(selected, ItemInfo) ? weapons.indexOf(selected) : -1;
			if (index >= 0)
				wanted = Std.int(shownBefore(index) / PER_PAGE);
			else if (page >= 0)
				wanted = page;
		}
		// The right arrow goes one page past the last.
		wanted = Std.int(Math.min(wanted, pages - 1));
		if (rebuilt || wanted != Std.int(inventory.mCurrentPage)) {
			inventory.mCurrentPage = pagination.currentPage = wanted;
			inventory.displayCategoryPage();
		}
		page = wanted;
	}

	/** Appends frames off the stage until the game's frame hiding stays above index 0 `overflow` slots past the limit. */
	function pad(overflow:Int):Void {
		var frames = inventory.mInventoryGridElements;
		while (frames.length < 2 * PER_PAGE + overflow)
			frames.push(new MovieClip());
	}

	/**
	 * Keeps one chest per kind, a new one if any, at the place of the first. The game stacks up to 99
	 * chests in one: the others of the kind are still the account's, counted by `decorate`.
	 */
	function stack(list:Vector<InventoryBaseInfo>):Void {
		var kept:Array<InventoryBaseInfo> = [];
		var slotOf:Map<Int, Int> = new Map();
		for (info in list) {
			var chest = Std.downcast(info, ChestInfo);
			if (chest == null || chest.isFromDungeonSummary()) {
				kept.push(info);
				continue;
			}
			var kind = Std.int(chest.gmId);
			var slot = slotOf.get(kind);
			if (slot == null) {
				slotOf.set(kind, kept.length);
				kept.push(chest);
			} else if (chest.isNew && !kept[slot].isNew) {
				kept[slot] = chest;
			}
		}
		list.splice(0, list.length);
		for (info in kept)
			list.push(info);
	}

	/** Entries before `end` that the pages count: the game skips equipped ones. */
	function shownBefore(end:Int):Int {
		var shown = 0;
		for (i in 0...end)
			if (!weapons[i].isEquipped)
				shown++;
		return shown;
	}

	/**
	 * The slot frames as the game means them: shown below its element count (the storage limit, for
	 * weapons), or all when it is 0; past it, where a slot is filled. And each stack's count: every
	 * chest of its kind the account has, read as it changes, since opening one does not rebuild the list.
	 */
	function decorate():Void {
		var items = inventory.mItems;
		var frames = inventory.mInventoryGridElements;
		var elements = Std.int(inventory.numElementsInCurrentCategory());
		var start = Std.int(inventory.mCurrentPage) * PER_PAGE;
		var account = inventory.mDBFacade.dbAccountInfo.inventoryInfo;
		for (i in 0...items.length) {
			var item = items[i];
			var filled = item.root.visible && item.mInfo != null;
			if (i < frames.length)
				frames[i].visible = elements == 0 || start + i < elements || filled;
			var chest = filled ? Std.downcast(item.mInfo, ChestInfo) : null;
			if (chest == null)
				continue;
			var label = item.mStackCountLabel;
			var count = chest.isFromDungeonSummary() ? Std.int(chest.count) : Std.int(account.chestCountOfType(chest.gmId));
			if (count > 1) {
				var text = "x" + count;
				if (label.text != text)
					label.text = text;
				label.visible = true;
			} else {
				label.visible = false;
			}
		}
	}
}
